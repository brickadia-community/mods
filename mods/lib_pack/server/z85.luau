--!nonstrict
-- Z85 (ZeroMQ RFC 32): every 4 bytes become 5 characters from an 85-character set. The
-- input must be a multiple of 4 bytes and the text a multiple of 5 characters.

local Slice = require("./slice")
local Bytes = require("./bytes")

local fail, check = Slice.fail, Slice.check
local sbyte = string.byte

local Z85 = {}

Z85.CHARS = "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ.-:+=^!/*?&<>()[]{}@%$#"

local CODE = table.create(85)
local VALUE = {}
-- VAL[b] is the value of byte b, or BAD when it isn't in the set: big enough to make any
-- group that holds it over 2^32 - 1, so one test finds both
local BAD = 2 ^ 40
local VAL = table.create(255, BAD)
VAL[0] = BAD
for i = 1, 85 do
	local c = sbyte(Z85.CHARS, i)
	CODE[i] = c
	VALUE[c] = i - 1
	VAL[c] = i - 1
end

-- groups between checks
local GROUPS = 4096

function Z85.encode(s: string): string
	local n = #s
	if n % 4 ~= 0 then
		fail("Z85 needs a multiple of 4 bytes, got " .. n)
	end
	local t = Bytes.toTable(s)
	local out = table.create(n // 4 * 5)
	local o = 0
	for from = 1, n, 4 * GROUPS do
		for i = from, math.min(from + 4 * GROUPS - 1, n), 4 do
			local v = ((t[i] * 256 + t[i + 1]) * 256 + t[i + 2]) * 256 + t[i + 3]
			local d5 = v % 85
			v //= 85
			local d4 = v % 85
			v //= 85
			local d3 = v % 85
			v //= 85
			local d2 = v % 85
			out[o + 1] = CODE[v // 85 + 1]
			out[o + 2] = CODE[d2 + 1]
			out[o + 3] = CODE[d3 + 1]
			out[o + 4] = CODE[d4 + 1]
			out[o + 5] = CODE[d5 + 1]
			o += 5
		end
		check()
	end
	return Bytes.toString(out, o)
end

-- Whether s is Z85 text: a multiple of 5 characters, all from the set.
function Z85.isText(s: string): boolean
	local n = #s
	if n % 5 ~= 0 then
		return false
	end
	for from = 1, n, 4096 do
		local stop = math.min(from + 4095, n)
		local part = { sbyte(s, from, stop) }
		for k = 1, stop - from + 1 do
			if VALUE[part[k]] == nil then
				return false
			end
		end
		check()
	end
	return true
end

-- With quiet, text that isn't Z85 (its length or a character) gives nil instead of an
-- error, and a group over 2^32 - 1 fails only once every character is known to be in the
-- set.
function Z85.decode(s: string, quiet: boolean?): string?
	local n = #s
	if n % 5 ~= 0 then
		if quiet then
			return nil
		end
		fail("Z85 text needs a multiple of 5 characters, got " .. n)
	end
	local t = Bytes.toTable(s)
	local out = table.create(n // 5 * 4)
	local o = 0
	local over = nil
	for from = 1, n, 5 * GROUPS do
		for i = from, math.min(from + 5 * GROUPS - 1, n), 5 do
			local v = (((VAL[t[i]] * 85 + VAL[t[i + 1]]) * 85 + VAL[t[i + 2]]) * 85 + VAL[t[i + 3]])
					* 85
				+ VAL[t[i + 4]]
			if v > 4294967295 then
				for k = i, i + 4 do
					if not VALUE[t[k]] then
						if quiet then
							return nil
						end
						fail(string.format("character %d (byte %d) isn't in the Z85 set", k, t[k]))
					end
				end
				if not quiet then
					fail(string.format("characters %d to %d are over 2^32 - 1", i, i + 4))
				end
				over = over or i
				v = 0
			end
			local lo = v % 65536
			local hi = (v - lo) / 65536
			out[o + 1] = hi // 256
			out[o + 2] = hi % 256
			out[o + 3] = lo // 256
			out[o + 4] = lo % 256
			o += 4
		end
		check()
	end
	if over then
		fail(string.format("characters %d to %d are over 2^32 - 1", over, over + 4))
	end
	return Bytes.toString(out, o)
end

return Z85
