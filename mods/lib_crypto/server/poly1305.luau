--!nonstrict
-- Poly1305 (RFC 8439) on the 64-bit integer type, in the 26-bit-limb layout
-- of poly1305-donna-32 (public domain, Andrew Moon): five limbs, so every
-- product sum fits in 64 bits.

local band, bor, lshift, rshift, bnot =
	integer.band, integer.bor, integer.lshift, integer.rshift, integer.bnot
local bcreate, blen, bcopy, readinteger, writeinteger, writeu8 =
	buffer.create, buffer.len, buffer.copy, buffer.readinteger, buffer.writeinteger, buffer.writeu8

local M26 = 0x3ffffffi
local M32 = 0xffffffffi

local Poly1305 = {}

-- Returns the 16-byte tag of `len` bytes of `msg` from `off` under the
-- one-time 32-byte key.
function Poly1305.mac(key: buffer, msg: buffer, off: number?, len: number?): buffer
	if blen(key) ~= 32 then
		error("Poly1305 key must be 32 bytes", 2)
	end
	off = off or 0
	len = len or blen(msg) - off

	-- r with the RFC's clamping, split into 26-bit limbs.
	local rlo = band(readinteger(key, 0), 0x0ffffffc0fffffffi)
	local rhi = band(readinteger(key, 8), 0x0ffffffc0ffffffci)
	local r0 = band(rlo, M26)
	local r1 = band(rshift(rlo, 26i), M26)
	local r2 = band(bor(rshift(rlo, 52i), lshift(rhi, 12i)), M26)
	local r3 = band(rshift(rhi, 14i), M26)
	local r4 = band(rshift(rhi, 40i), M26)
	-- 2^130 = 5 (mod p), so limb products past the top fold back times 5.
	local s1, s2, s3, s4 =
		r1 * 5i,
		r2 * 5i,
		r3 * 5i,
		r4 * 5i

	local h0, h1, h2, h3, h4 =
		0i,
		0i,
		0i,
		0i,
		0i
	local tail = bcreate(16)
	local pos, stop = off, off + len
	while pos < stop do
		local lo, hi, hibit
		if stop - pos >= 16 then
			lo, hi, hibit = readinteger(msg, pos), readinteger(msg, pos + 8), 0x1000000i
		else
			-- A short last block gets a 1 byte after it and no 2^128 bit.
			buffer.fill(tail, 0, 0)
			bcopy(tail, 0, msg, pos, stop - pos)
			writeu8(tail, stop - pos, 1)
			lo, hi, hibit = readinteger(tail, 0), readinteger(tail, 8), 0i
		end
		h0 += band(lo, M26)
		h1 += band(rshift(lo, 26i), M26)
		h2 += band(bor(rshift(lo, 52i), lshift(hi, 12i)), M26)
		h3 += band(rshift(hi, 14i), M26)
		h4 += bor(rshift(hi, 40i), hibit)

		local d0 = h0 * r0 + h1 * s4 + h2 * s3 + h3 * s2 + h4 * s1
		local d1 = h0 * r1 + h1 * r0 + h2 * s4 + h3 * s3 + h4 * s2
		local d2 = h0 * r2 + h1 * r1 + h2 * r0 + h3 * s4 + h4 * s3
		local d3 = h0 * r3 + h1 * r2 + h2 * r1 + h3 * r0 + h4 * s4
		local d4 = h0 * r4 + h1 * r3 + h2 * r2 + h3 * r1 + h4 * r0

		local c = rshift(d0, 26i)
		h0 = band(d0, M26)
		d1 += c
		c = rshift(d1, 26i)
		h1 = band(d1, M26)
		d2 += c
		c = rshift(d2, 26i)
		h2 = band(d2, M26)
		d3 += c
		c = rshift(d3, 26i)
		h3 = band(d3, M26)
		d4 += c
		c = rshift(d4, 26i)
		h4 = band(d4, M26)
		h0 += c * 5i
		c = rshift(h0, 26i)
		h0 = band(h0, M26)
		h1 += c

		pos += 16
	end

	-- Carry fully, then reduce mod p = 2^130 - 5 by computing h - p and
	-- keeping it when it doesn't go negative (selected without a branch).
	local c = rshift(h1, 26i)
	h1 = band(h1, M26)
	h2 += c
	c = rshift(h2, 26i)
	h2 = band(h2, M26)
	h3 += c
	c = rshift(h3, 26i)
	h3 = band(h3, M26)
	h4 += c
	c = rshift(h4, 26i)
	h4 = band(h4, M26)
	h0 += c * 5i
	c = rshift(h0, 26i)
	h0 = band(h0, M26)
	h1 += c

	local g0 = h0 + 5i
	c = rshift(g0, 26i)
	g0 = band(g0, M26)
	local g1 = h1 + c
	c = rshift(g1, 26i)
	g1 = band(g1, M26)
	local g2 = h2 + c
	c = rshift(g2, 26i)
	g2 = band(g2, M26)
	local g3 = h3 + c
	c = rshift(g3, 26i)
	g3 = band(g3, M26)
	local g4 = h4 + c - 0x4000000i

	-- All ones when g4 >= 0 (h >= p, take g), zero otherwise (keep h).
	local mask = rshift(g4, 63i) - 1i
	local keep = bnot(mask)
	h0 = bor(band(h0, keep), band(g0, mask))
	h1 = bor(band(h1, keep), band(g1, mask))
	h2 = bor(band(h2, keep), band(g2, mask))
	h3 = bor(band(h3, keep), band(g3, mask))
	h4 = bor(band(h4, keep), band(g4, mask))

	-- tag = (h + s) mod 2^128, in 32-bit words.
	local w0 = band(bor(h0, lshift(h1, 26i)), M32)
	local w1 = band(bor(rshift(h1, 6i), lshift(h2, 20i)), M32)
	local w2 = band(bor(rshift(h2, 12i), lshift(h3, 14i)), M32)
	local w3 = band(bor(rshift(h3, 18i), lshift(h4, 8i)), M32)
	local slo, shi = readinteger(key, 16), readinteger(key, 24)
	local f = w0 + band(slo, M32)
	w0 = band(f, M32)
	f = w1 + rshift(slo, 32i) + rshift(f, 32i)
	w1 = band(f, M32)
	f = w2 + band(shi, M32) + rshift(f, 32i)
	w2 = band(f, M32)
	f = w3 + rshift(shi, 32i) + rshift(f, 32i)
	w3 = band(f, M32)

	local tag = bcreate(16)
	writeinteger(tag, 0, bor(w0, lshift(w1, 32i)))
	writeinteger(tag, 8, bor(w2, lshift(w3, 32i)))
	return tag
end

return Poly1305
