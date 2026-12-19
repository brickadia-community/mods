--!nonstrict
-- HMAC (RFC 2104), HKDF (RFC 5869) and PBKDF2 (RFC 8018) over any hash module
-- with the sha256.luau interface. Arguments and results are buffers. A hash
-- with LITTLE_ENDIAN set (MD5) stores its message length little-endian.

local bcreate, blen, bcopy, readu8, writeu8, readu32, writeu32 =
	buffer.create,
	buffer.len,
	buffer.copy,
	buffer.readu8,
	buffer.writeu8,
	buffer.readu32,
	buffer.writeu32
local bxor, byteswap = bit32.bxor, bit32.byteswap

local Mac = {}

-- The hash states after the inner and outer key blocks. Computing them once
-- lets PBKDF2 spend two compressions per iteration instead of four.
function Mac.keyStates(H, key: buffer)
	local block = H.BLOCK
	if blen(key) > block then
		key = H.digest(key)
	end
	local ipad, opad = bcreate(block), bcreate(block)
	local keyLen = blen(key)
	for i = 0, block - 1 do
		local k = if i < keyLen then readu8(key, i) else 0
		writeu8(ipad, i, bxor(k, 0x36))
		writeu8(opad, i, bxor(k, 0x5c))
	end
	local inner, outer = H.init(), H.init()
	H.compress(inner, ipad, 0, 1)
	H.compress(outer, opad, 0, 1)
	return inner, outer
end

-- HMAC from precomputed key states, which are left unchanged.
function Mac.withStates(H, inner, outer, msg: buffer): buffer
	local s = H.init()
	H.copy(s, inner)
	local innerDigest = H.finish(s, msg, 0, blen(msg), H.BLOCK)
	H.copy(s, outer)
	return H.finish(s, innerDigest, 0, H.SIZE, H.BLOCK)
end

function Mac.hmac(H, key: buffer, msg: buffer): buffer
	local inner, outer = Mac.keyStates(H, key)
	return Mac.withStates(H, inner, outer, msg)
end

function Mac.hkdfExtract(H, salt: buffer?, ikm: buffer): buffer
	if salt == nil or blen(salt) == 0 then
		salt = bcreate(H.SIZE)
	end
	return Mac.hmac(H, salt, ikm)
end

function Mac.hkdfExpand(H, prk: buffer, info: buffer?, length: number): buffer?
	local size = H.SIZE
	if length < 0 or length > 255 * size or length % 1 ~= 0 then
		return nil
	end
	info = info or bcreate(0)
	local infoLen = blen(info)
	local inner, outer = Mac.keyStates(H, prk)
	local out = bcreate(length)
	-- T(i) = HMAC(PRK, T(i-1) || info || i), with T(0) empty.
	local firstMsg = bcreate(infoLen + 1)
	bcopy(firstMsg, 0, info, 0, infoLen)
	writeu8(firstMsg, infoLen, 1)
	local t = Mac.withStates(H, inner, outer, firstMsg)
	local msg = bcreate(size + infoLen + 1)
	bcopy(msg, size, info, 0, infoLen)
	local pos, i = 0, 1
	while true do
		local n = math.min(size, length - pos)
		bcopy(out, pos, t, 0, n)
		pos += n
		if pos >= length then
			return out
		end
		i += 1
		bcopy(msg, 0, t, 0, size)
		writeu8(msg, size + infoLen, i)
		t = Mac.withStates(H, inner, outer, msg)
	end
end

function Mac.hkdf(H, ikm: buffer, salt: buffer?, info: buffer?, length: number): buffer?
	return Mac.hkdfExpand(H, Mac.hkdfExtract(H, salt, ikm), info, length)
end

-- PBKDF2 with HMAC-H as a job that can run in slices across ticks:
-- `job:step(n)` runs at most n iterations and returns true when the key is
-- ready in `job.result`. `job:save()` and the `resume` argument carry the
-- progress as plain strings and numbers. Returns nil for a bad iteration count
-- or length.
local Job = {}
Job.__index = Job

function Mac.pbkdf2Job(
	H,
	password: buffer,
	salt: buffer,
	iterations: number,
	length: number,
	resume
)
	if iterations < 1 or iterations % 1 ~= 0 or length < 1 or length % 1 ~= 0 then
		return nil
	end
	local size, block = H.SIZE, H.BLOCK
	if length > 0xffffffff * size then
		return nil
	end
	local inner, outer = Mac.keyStates(H, password)

	-- Every later HMAC hashes a `size`-byte message after one key block, so
	-- its last block is the same padding each time: only the first `size`
	-- bytes change.
	local pad = bcreate(block)
	writeu8(pad, size, 0x80)
	local bits = (block + size) * 8
	if H.LITTLE_ENDIAN then
		writeu32(pad, block - 8, bits)
	else
		writeu32(pad, block - 4, byteswap(bits))
	end

	local saltLen = blen(salt)
	local first = bcreate(saltLen + 4)
	bcopy(first, 0, salt, 0, saltLen)
	local blocks = (length + size - 1) // size
	local job = setmetatable({
		H = H,
		inner = inner,
		outer = outer,
		pad = pad,
		first = first,
		saltLen = saltLen,
		iterations = iterations,
		length = length,
		blocks = blocks,
		state = H.init(),
		u = bcreate(size),
		acc = bcreate(size),
		out = bcreate(blocks * size),
		index = 1, -- output block being computed
		done = 0, -- iterations finished for that block
		result = nil,
	}, Job)
	if resume then
		job.index, job.done = resume.index, resume.done
		buffer.writestring(job.u, 0, resume.u)
		buffer.writestring(job.acc, 0, resume.acc)
		buffer.writestring(job.out, 0, resume.out)
	end
	return job
end

-- Runs at most `budget` iterations, rounded down: the loop below runs whole iterations, so
-- a fraction must not count as one.
function Job:step(budget: number): boolean
	if self.result then
		return true
	end
	budget = math.floor(budget)
	local H, inner, outer, pad, s, u, acc =
		self.H, self.inner, self.outer, self.pad, self.state, self.u, self.acc
	local size, iterations = H.SIZE, self.iterations
	local compress, copy, write = H.compress, H.copy, H.write
	local lastWord = size - 4
	while self.index <= self.blocks do
		if budget < 1 then
			return false
		end
		if self.done == 0 then
			writeu32(self.first, self.saltLen, byteswap(self.index))
			local u1 = Mac.withStates(H, inner, outer, self.first)
			bcopy(u, 0, u1, 0, size)
			bcopy(acc, 0, u1, 0, size)
			self.done = 1
			budget -= 1
		end
		local n = math.min(iterations - self.done, budget)
		for _ = 1, n do
			bcopy(pad, 0, u, 0, size)
			copy(s, inner)
			compress(s, pad, 0, 1)
			write(s, pad, 0)
			copy(s, outer)
			compress(s, pad, 0, 1)
			write(s, u, 0)
			for w = 0, lastWord, 4 do
				writeu32(acc, w, bxor(readu32(acc, w), readu32(u, w)))
			end
		end
		self.done += n
		budget -= n
		if self.done == iterations then
			bcopy(self.out, (self.index - 1) * size, acc, 0, size)
			self.index += 1
			self.done = 0
		end
	end
	local out = self.out
	if blen(out) ~= self.length then
		out = bcreate(self.length)
		bcopy(out, 0, self.out, 0, self.length)
	end
	self.result = out
	return true
end

function Job:save()
	local tostr = buffer.tostring
	return {
		index = self.index,
		done = self.done,
		u = tostr(self.u),
		acc = tostr(self.acc),
		out = tostr(self.out),
	}
end

function Mac.pbkdf2(H, password: buffer, salt: buffer, iterations: number, length: number): buffer?
	local job = Mac.pbkdf2Job(H, password, salt, iterations, length)
	if job == nil then
		return nil
	end
	job:step(math.huge)
	return job.result
end

return Mac
