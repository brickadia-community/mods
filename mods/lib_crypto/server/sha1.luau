--!nonstrict
-- SHA-1 (FIPS 180-4) on 32-bit words held in numbers, with bit32. Broken: chosen-prefix
-- collisions are practical. It is here for formats that name it (UUID version 5, HMAC-SHA1
-- for TOTP, old checksums), never to protect anything new.
--
-- Same state interface as sha256.luau: a table of five words.

local band, bor, bxor, lrotate, byteswap =
	bit32.band, bit32.bor, bit32.bxor, bit32.lrotate, bit32.byteswap
local bcreate, blen, bcopy, readu32, writeu32, writeu8 =
	buffer.create, buffer.len, buffer.copy, buffer.readu32, buffer.writeu32, buffer.writeu8

local M32 = 4294967296

local W = table.create(80, 0)

local Sha1 = { BLOCK = 64, SIZE = 20, NAME = "sha1" }

function Sha1.init()
	return { 0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476, 0xc3d2e1f0 }
end

function Sha1.copy(dst, src)
	table.move(src, 1, 5, 1, dst)
end

-- Runs the compression function over `count` 64-byte blocks of `buf`
-- starting at byte `off`.
function Sha1.compress(state, buf: buffer, off: number, count: number)
	local h0, h1, h2, h3, h4 = state[1], state[2], state[3], state[4], state[5]
	for blockStart = off, off + (count - 1) * 64, 64 do
		for i = 1, 16 do
			W[i] = byteswap(readu32(buf, blockStart + i * 4 - 4))
		end
		for i = 17, 80 do
			W[i] = lrotate(bxor(W[i - 3], W[i - 8], W[i - 14], W[i - 16]), 1)
		end
		local a, b, c, d, e = h0, h1, h2, h3, h4
		for i = 1, 20 do
			-- Ch(b, c, d) as a select
			local t = lrotate(a, 5) + bxor(d, band(b, bxor(c, d))) + e + 0x5a827999 + W[i]
			e, d, c, b, a = d, c, lrotate(b, 30), a, t % M32
		end
		for i = 21, 40 do
			local t = lrotate(a, 5) + bxor(b, c, d) + e + 0x6ed9eba1 + W[i]
			e, d, c, b, a = d, c, lrotate(b, 30), a, t % M32
		end
		for i = 41, 60 do
			-- Maj(b, c, d)
			local t = lrotate(a, 5) + bor(band(b, c), band(d, bor(b, c))) + e + 0x8f1bbcdc + W[i]
			e, d, c, b, a = d, c, lrotate(b, 30), a, t % M32
		end
		for i = 61, 80 do
			local t = lrotate(a, 5) + bxor(b, c, d) + e + 0xca62c1d6 + W[i]
			e, d, c, b, a = d, c, lrotate(b, 30), a, t % M32
		end
		h0, h1, h2, h3, h4 =
			(h0 + a) % M32, (h1 + b) % M32, (h2 + c) % M32, (h3 + d) % M32, (h4 + e) % M32
	end
	state[1], state[2], state[3], state[4], state[5] = h0, h1, h2, h3, h4
end

-- Writes the 20-byte digest of `state` into `out` at `off`.
function Sha1.write(state, out: buffer, off: number)
	for i = 1, 5 do
		writeu32(out, off + i * 4 - 4, byteswap(state[i]))
	end
end

-- See Sha256.finish: hashes `len` bytes of `buf` from `off` on top of `state`, which has
-- already absorbed `prefixLen` bytes (a multiple of 64). `state` is used up.
function Sha1.finish(state, buf: buffer, off: number, len: number, prefixLen: number): buffer
	local full = len // 64
	if full > 0 then
		Sha1.compress(state, buf, off, full)
	end
	local rest = len - full * 64
	local tailLen = if rest < 56 then 64 else 128
	local tail = bcreate(tailLen)
	bcopy(tail, 0, buf, off + full * 64, rest)
	writeu8(tail, rest, 0x80)
	local bits = (prefixLen + len) * 8
	writeu32(tail, tailLen - 8, byteswap(bits // M32))
	writeu32(tail, tailLen - 4, byteswap(bits % M32))
	Sha1.compress(state, tail, 0, tailLen // 64)
	local out = bcreate(20)
	Sha1.write(state, out, 0)
	return out
end

function Sha1.digest(buf: buffer): buffer
	return Sha1.finish(Sha1.init(), buf, 0, blen(buf), 0)
end

return Sha1
