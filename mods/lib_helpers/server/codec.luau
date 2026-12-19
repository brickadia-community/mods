--!nonstrict
-- Hex and base64 text (RFC 4648). Each takes a string or a buffer. Encoders return
-- strings; decoders return strings (or a buffer when asked), or nil for malformed text.

local Codec = {}

-- Builtins are cached in locals: global lookups cost far more than the operations
-- themselves in the interpreter.
local bcreate, blen, bfromstring, btostring =
	buffer.create, buffer.len, buffer.fromstring, buffer.tostring
local readu8, readu16, writeu8, writeu16 =
	buffer.readu8, buffer.readu16, buffer.writeu8, buffer.writeu16
local sbyte, sfind = string.byte, string.find

local function buf(v, name: string): buffer
	local t = type(v)
	if t == "buffer" then
		return v
	elseif t == "string" then
		return bfromstring(v)
	end
	error(`{name}: expected a string or a buffer, got {typeof(v)}`, 3)
end

-- Each byte maps to its two lowercase digits packed as one little-endian u16, so encoding
-- is one table read and one write per byte.
local HEX_PAIR = table.create(256, 0)
-- Every valid digit pair (either case) as a u16 maps back to its byte.
local HEX_BYTE = {}
do
	local digits = "0123456789abcdef"
	for b = 0, 255 do
		HEX_PAIR[b + 1] = sbyte(digits, b // 16 + 1) + sbyte(digits, b % 16 + 1) * 256
	end
	local values = {}
	for i = 0, 15 do
		local c = sbyte(digits, i + 1)
		values[c] = i
		values[sbyte(string.upper(string.char(c)))] = i
	end
	for c1, v1 in values do
		for c2, v2 in values do
			HEX_BYTE[c1 + c2 * 256] = v1 * 16 + v2
		end
	end
end

-- The bytes of v as lowercase hex digits.
function Codec.hex(v): string
	local b = buf(v, "hex")
	local n = blen(b)
	local out = bcreate(n * 2)
	for i = 0, n - 1 do
		writeu16(out, i * 2, HEX_PAIR[readu8(b, i) + 1])
	end
	return btostring(out)
end

-- The bytes hex text v spells. Upper and lower case digits are accepted; anything else, or
-- an odd length, gives nil.
function Codec.unhex(v): string?
	local b = buf(v, "unhex")
	local n = blen(b)
	if n % 2 ~= 0 then
		return nil
	end
	local out = bcreate(n // 2)
	for i = 0, n // 2 - 1 do
		local byte = HEX_BYTE[readu16(b, i * 2)]
		if byte == nil then
			return nil
		end
		writeu8(out, i, byte)
	end
	return btostring(out)
end

-- Two output characters per 12 input bits, packed as u16 like HEX_PAIR.
local function makeAlphabet(chars: string)
	local pairs12 = table.create(4096, 0)
	for v = 0, 4095 do
		pairs12[v + 1] = sbyte(chars, v // 64 + 1) + sbyte(chars, v % 64 + 1) * 256
	end
	local values = {}
	for i = 1, 64 do
		values[sbyte(chars, i)] = i - 1
	end
	return { pairs12 = pairs12, chars = chars, values = values }
end

local STD = makeAlphabet("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/")
local URL = makeAlphabet("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
local PAD = 61 -- "="

export type Options = {
	url: boolean?,
	loose: boolean?,
	buffer: boolean?,
}

-- v as base64 text: the standard alphabet with "=" padding, or with url the URL-safe
-- alphabet (- and _) without padding.
function Codec.base64(v, options: Options?): string
	local url = options ~= nil and options.url == true
	local alpha = if url then URL else STD
	local pad = not url
	local b = buf(v, "base64")
	local n = blen(b)
	local full = n // 3
	local rest = n - full * 3
	local outLen = full * 4
	if rest > 0 then
		outLen += if pad then 4 else rest + 1
	end
	local out = bcreate(outLen)
	local p = alpha.pairs12
	local o = 0
	for i = 0, full * 3 - 1, 3 do
		local x = readu8(b, i) * 65536 + readu8(b, i + 1) * 256 + readu8(b, i + 2)
		writeu16(out, o, p[x // 4096 + 1])
		writeu16(out, o + 2, p[x % 4096 + 1])
		o += 4
	end
	local chars = alpha.chars
	if rest == 1 then
		local x = readu8(b, n - 1)
		writeu8(out, o, sbyte(chars, x // 4 + 1))
		writeu8(out, o + 1, sbyte(chars, (x % 4) * 16 + 1))
		if pad then
			writeu8(out, o + 2, PAD)
			writeu8(out, o + 3, PAD)
		end
	elseif rest == 2 then
		local x = readu8(b, n - 2) * 256 + readu8(b, n - 1)
		writeu8(out, o, sbyte(chars, x // 1024 + 1))
		writeu8(out, o + 1, sbyte(chars, (x // 16) % 64 + 1))
		writeu8(out, o + 2, sbyte(chars, (x % 16) * 4 + 1))
		if pad then
			writeu8(out, o + 3, PAD)
		end
	end
	return btostring(out)
end

-- The bytes base64 text v spells, or nil. By default decoding is strict, so each byte
-- string has exactly one accepted text: padding must match the alphabet's rule (standard
-- text is padded, url text isn't), and the unused low bits of the last character must be
-- zero. With loose, the text ends at its first "=" (what follows is ignored), padding isn't
-- needed and the unused bits may hold anything; a character outside the alphabet, or a
-- length that leaves one character over, still gives nil. With buffer, the bytes come back
-- as a buffer.
function Codec.unbase64(v, options: Options?): any
	local url, loose, asBuffer = false, false, false
	if options then
		url, loose, asBuffer = options.url == true, options.loose == true, options.buffer == true
	end
	local alpha = if url then URL else STD
	local b = buf(v, "unbase64")
	local n = blen(b)
	if loose then
		local eq = if type(v) == "string"
			then sfind(v, "=", 1, true)
			else sfind(btostring(b), "=", 1, true)
		if eq then
			n = eq - 1
		end
	elseif not url then
		if n % 4 ~= 0 then
			return nil
		end
		if n > 0 and readu8(b, n - 1) == PAD then
			n -= 1
			if readu8(b, n - 1) == PAD then
				n -= 1
			end
		end
	end
	local rest = n % 4
	if rest == 1 then
		return nil
	end
	local full = n // 4
	local out = bcreate(full * 3 + (if rest == 0 then 0 else rest - 1))
	local values = alpha.values
	local o = 0
	for i = 0, full * 4 - 1, 4 do
		local c1, c2 = values[readu8(b, i)], values[readu8(b, i + 1)]
		local c3, c4 = values[readu8(b, i + 2)], values[readu8(b, i + 3)]
		if not (c1 and c2 and c3 and c4) then
			return nil
		end
		local x = c1 * 262144 + c2 * 4096 + c3 * 64 + c4
		writeu8(out, o, x // 65536)
		writeu8(out, o + 1, (x // 256) % 256)
		writeu8(out, o + 2, x % 256)
		o += 3
	end
	local i = full * 4
	if rest == 2 then
		local c1, c2 = values[readu8(b, i)], values[readu8(b, i + 1)]
		if not (c1 and c2) or (not loose and c2 % 16 ~= 0) then
			return nil
		end
		writeu8(out, o, c1 * 4 + c2 // 16)
	elseif rest == 3 then
		local c1, c2, c3 = values[readu8(b, i)], values[readu8(b, i + 1)], values[readu8(b, i + 2)]
		if not (c1 and c2 and c3) or (not loose and c3 % 4 ~= 0) then
			return nil
		end
		local x = c1 * 4096 + c2 * 64 + c3
		writeu8(out, o, x // 1024)
		writeu8(out, o + 1, (x // 4) % 256)
	end
	return if asBuffer then out else btostring(out)
end

return Codec
