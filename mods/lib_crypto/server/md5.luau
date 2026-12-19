--!nonstrict
-- MD5 (RFC 1321) on 32-bit words held in numbers, with bit32. Broken: collisions take
-- seconds to find. It is here for formats that name it (UUID version 3, old checksums),
-- never to protect anything.
--
-- Same state interface as sha256.luau: a table of four words. MD5 reads its words and
-- writes its length and digest little-endian, so LITTLE_ENDIAN tells mac.luau to lay out
-- its padding that way.

local band, bor, bxor, bnot, lrotate = bit32.band, bit32.bor, bit32.bxor, bit32.bnot, bit32.lrotate
local bcreate, blen, bcopy, readu32, writeu32, writeu8 =
	buffer.create, buffer.len, buffer.copy, buffer.readu32, buffer.writeu32, buffer.writeu8

local M32 = 4294967296

-- floor(abs(sin(i)) * 2^32) for i = 1..64
-- stylua: ignore
local K = {
	0xd76aa478, 0xe8c7b756, 0x242070db, 0xc1bdceee, 0xf57c0faf, 0x4787c62a, 0xa8304613, 0xfd469501,
	0x698098d8, 0x8b44f7af, 0xffff5bb1, 0x895cd7be, 0x6b901122, 0xfd987193, 0xa679438e, 0x49b40821,
	0xf61e2562, 0xc040b340, 0x265e5a51, 0xe9b6c7aa, 0xd62f105d, 0x02441453, 0xd8a1e681, 0xe7d3fbc8,
	0x21e1cde6, 0xc33707d6, 0xf4d50d87, 0x455a14ed, 0xa9e3e905, 0xfcefa3f8, 0x676f02d9, 0x8d2a4c8a,
	0xfffa3942, 0x8771f681, 0x6d9d6122, 0xfde5380c, 0xa4beea44, 0x4bdecfa9, 0xf6bb4b60, 0xbebfbc70,
	0x289b7ec6, 0xeaa127fa, 0xd4ef3085, 0x04881d05, 0xd9d4d039, 0xe6db99e5, 0x1fa27cf8, 0xc4ac5665,
	0xf4292244, 0x432aff97, 0xab9423a7, 0xfc93a039, 0x655b59c3, 0x8f0ccc92, 0xffeff47d, 0x85845dd1,
	0x6fa87e4f, 0xfe2ce6e0, 0xa3014314, 0x4e0811a1, 0xf7537e82, 0xbd3af235, 0x2ad7d2bb, 0xeb86d391,
}

-- stylua: ignore
local S = {
	7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
	5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
	4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
	6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21,
}

-- the message word (1-based) each of the 64 steps reads
local G = table.create(64, 0)
for i = 0, 63 do
	local g
	if i < 16 then
		g = i
	elseif i < 32 then
		g = (5 * i + 1) % 16
	elseif i < 48 then
		g = (3 * i + 5) % 16
	else
		g = (7 * i) % 16
	end
	G[i + 1] = g + 1
end

local X = table.create(16, 0)

local Md5 = { BLOCK = 64, SIZE = 16, NAME = "md5", LITTLE_ENDIAN = true }

function Md5.init()
	return { 0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476 }
end

function Md5.copy(dst, src)
	table.move(src, 1, 4, 1, dst)
end

-- Runs the compression function over `count` 64-byte blocks of `buf`
-- starting at byte `off`.
function Md5.compress(state, buf: buffer, off: number, count: number)
	local h0, h1, h2, h3 = state[1], state[2], state[3], state[4]
	for blockStart = off, off + (count - 1) * 64, 64 do
		for i = 1, 16 do
			X[i] = readu32(buf, blockStart + i * 4 - 4)
		end
		local a, b, c, d = h0, h1, h2, h3
		for i = 1, 16 do
			-- round 1: (b and c) or (not b and d), as a select
			a, d, c, b =
				d,
				c,
				b,
				(b + lrotate(a + bxor(d, band(b, bxor(c, d))) + K[i] + X[G[i]], S[i])) % M32
		end
		for i = 17, 32 do
			-- round 2: (b and d) or (c and not d)
			a, d, c, b =
				d,
				c,
				b,
				(b + lrotate(a + bxor(c, band(d, bxor(b, c))) + K[i] + X[G[i]], S[i])) % M32
		end
		for i = 33, 48 do
			a, d, c, b = d, c, b, (b + lrotate(a + bxor(b, c, d) + K[i] + X[G[i]], S[i])) % M32
		end
		for i = 49, 64 do
			a, d, c, b =
				d, c, b, (b + lrotate(a + bxor(c, bor(b, bnot(d))) + K[i] + X[G[i]], S[i])) % M32
		end
		h0, h1, h2, h3 = (h0 + a) % M32, (h1 + b) % M32, (h2 + c) % M32, (h3 + d) % M32
	end
	state[1], state[2], state[3], state[4] = h0, h1, h2, h3
end

-- Writes the 16-byte digest of `state` into `out` at `off`.
function Md5.write(state, out: buffer, off: number)
	for i = 1, 4 do
		writeu32(out, off + i * 4 - 4, state[i])
	end
end

-- See Sha256.finish: hashes `len` bytes of `buf` from `off` on top of `state`, which has
-- already absorbed `prefixLen` bytes (a multiple of 64). `state` is used up.
function Md5.finish(state, buf: buffer, off: number, len: number, prefixLen: number): buffer
	local full = len // 64
	if full > 0 then
		Md5.compress(state, buf, off, full)
	end
	local rest = len - full * 64
	local tailLen = if rest < 56 then 64 else 128
	local tail = bcreate(tailLen)
	bcopy(tail, 0, buf, off + full * 64, rest)
	writeu8(tail, rest, 0x80)
	local bits = (prefixLen + len) * 8
	writeu32(tail, tailLen - 8, bits % M32)
	writeu32(tail, tailLen - 4, bits // M32)
	Md5.compress(state, tail, 0, tailLen // 64)
	local out = bcreate(16)
	Md5.write(state, out, 0)
	return out
end

function Md5.digest(buf: buffer): buffer
	return Md5.finish(Md5.init(), buf, 0, blen(buf), 0)
end

return Md5
