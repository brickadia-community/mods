--!nonstrict
-- Byte helpers: hex and base64 text (RFC 4648, from lib_helpers), a constant-time compare,
-- and string/buffer conversion. Functions take a string or a buffer; encoders
-- return strings and decoders return strings, or nil for malformed text.

local Helpers = require("@lib_helpers/server/api")

local Bytes = {}

-- Builtins are cached in locals: global lookups cost far more than the
-- operations themselves in the interpreter.
local blen, bfromstring, btostring = buffer.len, buffer.fromstring, buffer.tostring
local readu8, readu32 = buffer.readu8, buffer.readu32
local bor, bxor = bit32.bor, bit32.bxor

-- Accepts a string or a buffer and returns a buffer (strings are copied).
function Bytes.buf(v): buffer
	local t = type(v)
	if t == "buffer" then
		return v
	elseif t == "string" then
		return bfromstring(v)
	end
	error("expected a string or a buffer, got " .. t, 3)
end

function Bytes.str(v): string
	if type(v) == "string" then
		return v
	end
	return btostring(Bytes.buf(v))
end

-- Hex and base64 come from lib_helpers, so every mod reads and writes them alike.
local hex, unhex, base64, unbase64 = Helpers.hex, Helpers.unhex, Helpers.base64, Helpers.unbase64
local URL = table.freeze({ url = true })

Bytes.hex = hex
-- Upper and lower case digits are accepted; anything else, or an odd length, gives nil.
Bytes.unhex = unhex

-- Standard base64 with "=" padding. Decoding is strict, so each byte string has exactly one
-- accepted text form: padding must match, and the unused low bits of the last character must
-- be zero.
Bytes.base64 = {
	encode = function(v): string
		return base64(v)
	end,
	decode = function(v): string?
		return unbase64(v)
	end,
}

-- URL-safe base64 without padding; padded text is rejected.
Bytes.base64url = {
	encode = function(v): string
		return base64(v, URL)
	end,
	decode = function(v): string?
		return unbase64(v, URL)
	end,
}

-- Constant-time compare --------------------------------------------------

-- Lengths are public; the contents are compared without an early exit so the
-- time doesn't depend on where the first difference is.
function Bytes.equal(a, b): boolean
	local x, y = Bytes.buf(a), Bytes.buf(b)
	local n = blen(x)
	if blen(y) ~= n then
		return false
	end
	local acc = 0
	local i = 0
	while i + 4 <= n do
		acc = bor(acc, bxor(readu32(x, i), readu32(y, i)))
		i += 4
	end
	while i < n do
		acc = bor(acc, bxor(readu8(x, i), readu8(y, i)))
		i += 1
	end
	return acc == 0
end

return Bytes
