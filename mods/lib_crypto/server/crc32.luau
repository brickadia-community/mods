--!nonstrict
-- CRC-32 (IEEE 802.3 / ISO 3309, reflected polynomial 0xEDB88320). A checksum
-- against accidents only: anyone can forge a matching value.

local Helpers = require("@lib_helpers/server/api")

local Bytes = require("./bytes")

local bxor, rshift, bnot = bit32.bxor, bit32.rshift, bit32.bnot
local blen, readu8, readu32 = buffer.len, buffer.readu8, buffer.readu32

-- Slicing-by-4: T0 is the classic byte table, Tk advances k more zero bytes,
-- so four input bytes cost one word read and four lookups.
local T0, T1, T2, T3 =
	table.create(256, 0), table.create(256, 0), table.create(256, 0), table.create(256, 0)
for n = 0, 255 do
	local c = n
	for _ = 1, 8 do
		if c % 2 == 1 then
			c = bxor(0xEDB88320, rshift(c, 1))
		else
			c = rshift(c, 1)
		end
	end
	T0[n + 1] = c
end
for n = 0, 255 do
	local c = T0[n + 1]
	c = bxor(T0[c % 256 + 1], rshift(c, 8))
	T1[n + 1] = c
	c = bxor(T0[c % 256 + 1], rshift(c, 8))
	T2[n + 1] = c
	c = bxor(T0[c % 256 + 1], rshift(c, 8))
	T3[n + 1] = c
end

-- Returns the CRC as a number from 0 through 4294967295. Pass a previous
-- result as `crc` to continue over more data.
local function crc32(v, crc: number?): number
	local b = Bytes.buf(v)
	local n = blen(b)
	local c = bnot(if crc == nil then 0 else Helpers.plain(crc))
	local i = 0
	while i + 4 <= n do
		-- The CRC is reflected, so a little-endian word lines up with it.
		c = bxor(c, readu32(b, i))
		c = bxor(
			T3[c % 256 + 1],
			T2[(c // 256) % 256 + 1],
			T1[(c // 65536) % 256 + 1],
			T0[c // 16777216 + 1]
		)
		i += 4
	end
	while i < n do
		c = bxor(T0[bxor(c, readu8(b, i)) % 256 + 1], rshift(c, 8))
		i += 1
	end
	return bnot(c)
end

return crc32
