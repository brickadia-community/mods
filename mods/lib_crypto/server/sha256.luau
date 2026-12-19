--!nonstrict
-- SHA-256 (FIPS 180-4) on 32-bit words held in numbers, with bit32.
--
-- The state is a table of eight words, so HMAC and PBKDF2 can keep the state
-- after the key block and reuse it.

local band, bxor, rrotate, rshift, byteswap =
	bit32.band, bit32.bxor, bit32.rrotate, bit32.rshift, bit32.byteswap
local bcreate, blen, bcopy, readu32, writeu32, writeu8 =
	buffer.create, buffer.len, buffer.copy, buffer.readu32, buffer.writeu32, buffer.writeu8

local M32 = 4294967296

-- stylua: ignore
local K = {
	0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
	0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
	0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
	0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
	0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
	0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
	0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
	0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
}

-- stylua: ignore
local IV = {
	0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19
}

local W = table.create(64, 0)

local Sha256 = { BLOCK = 64, SIZE = 32, NAME = "sha256" }

function Sha256.init()
	return table.clone(IV)
end

function Sha256.copy(dst, src)
	table.move(src, 1, 8, 1, dst)
end

-- Runs the compression function over `count` 64-byte blocks of `buf`
-- starting at byte `off`.
function Sha256.compress(state, buf: buffer, off: number, count: number)
	local h0, h1, h2, h3, h4, h5, h6, h7 =
		state[1], state[2], state[3], state[4], state[5], state[6], state[7], state[8]
	for blockStart = off, off + (count - 1) * 64, 64 do
		for i = 1, 16 do
			W[i] = byteswap(readu32(buf, blockStart + i * 4 - 4))
		end
		for i = 17, 64 do
			local w15, w2 = W[i - 15], W[i - 2]
			local s0 = bxor(rrotate(w15, 7), rrotate(w15, 18), rshift(w15, 3))
			local s1 = bxor(rrotate(w2, 17), rrotate(w2, 19), rshift(w2, 10))
			W[i] = (W[i - 16] + s0 + W[i - 7] + s1) % M32
		end
		local a, b, c, d, e, f, g, h = h0, h1, h2, h3, h4, h5, h6, h7
		for i = 1, 64 do
			local t1 = h
				+ bxor(rrotate(e, 6), rrotate(e, 11), rrotate(e, 25))
				+ bxor(g, band(e, bxor(f, g)))
				+ K[i]
				+ W[i]
			local t2 = bxor(rrotate(a, 2), rrotate(a, 13), rrotate(a, 22))
				+ bxor(band(a, b), band(a, c), band(b, c))
			h, g, f = g, f, e
			e = (d + t1) % M32
			d, c, b = c, b, a
			a = (t1 + t2) % M32
		end
		h0, h1, h2, h3 = (h0 + a) % M32, (h1 + b) % M32, (h2 + c) % M32, (h3 + d) % M32
		h4, h5, h6, h7 = (h4 + e) % M32, (h5 + f) % M32, (h6 + g) % M32, (h7 + h) % M32
	end
	state[1], state[2], state[3], state[4], state[5], state[6], state[7], state[8] =
		h0, h1, h2, h3, h4, h5, h6, h7
end

-- Writes the 32-byte digest of `state` into `out` at `off`.
function Sha256.write(state, out: buffer, off: number)
	for i = 1, 8 do
		writeu32(out, off + i * 4 - 4, byteswap(state[i]))
	end
end

-- Hashes `len` bytes of `buf` from `off` on top of `state`, which has already
-- absorbed `prefixLen` bytes (a multiple of 64), and returns the digest.
-- `state` is used up.
function Sha256.finish(state, buf: buffer, off: number, len: number, prefixLen: number): buffer
	local full = len // 64
	if full > 0 then
		Sha256.compress(state, buf, off, full)
	end
	local rest = len - full * 64
	local tailLen = if rest < 56 then 64 else 128
	local tail = bcreate(tailLen)
	bcopy(tail, 0, buf, off + full * 64, rest)
	writeu8(tail, rest, 0x80)
	local bits = (prefixLen + len) * 8
	writeu32(tail, tailLen - 8, byteswap(bits // M32))
	writeu32(tail, tailLen - 4, byteswap(bits % M32))
	Sha256.compress(state, tail, 0, tailLen // 64)
	local out = bcreate(32)
	Sha256.write(state, out, 0)
	return out
end

function Sha256.digest(buf: buffer): buffer
	return Sha256.finish(Sha256.init(), buf, 0, blen(buf), 0)
end

return Sha256
