--!nonstrict
-- Strings to byte tables and back. The codecs work on tables of byte values, which the
-- game's Luau reads and writes several times faster than buffers.

local Slice = require("./slice")

local Bytes = {}

local sbyte, schar, unpack, move, concat =
	string.byte, string.char, table.unpack, table.move, table.concat

local CHUNK = 4096

function Bytes.toTable(s: string, i: number?, j: number?)
	local first = i or 1
	local last = j or #s
	Slice.room((last - first + 1) * Slice.SLOT_SECONDS)
	local t = table.create(math.max(last - first + 1, 0))
	local k = 1
	while first <= last do
		local stop = math.min(first + CHUNK - 1, last)
		move({ sbyte(s, first, stop) }, 1, stop - first + 1, k, t)
		k += stop - first + 1
		first = stop + 1
		Slice.check()
	end
	return t
end

function Bytes.toString(t, n: number, from: number?): string
	local i = from or 1
	if n - i + 1 <= CHUNK then
		return schar(unpack(t, i, n))
	end
	local parts = {}
	while i <= n do
		local stop = math.min(i + CHUNK - 1, n)
		parts[#parts + 1] = schar(unpack(t, i, stop))
		i = stop + 1
		Slice.check()
	end
	return concat(parts)
end

-- Accepts a string or a buffer; anything else is a caller's mistake.
function Bytes.arg(v, what: string, level: number?): string
	if type(v) == "string" then
		return v
	elseif type(v) == "buffer" then
		return buffer.tostring(v)
	end
	error(what .. ": expected a string or a buffer, got " .. typeof(v), (level or 2) + 1)
end

return Bytes
