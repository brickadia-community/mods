--!nonstrict
-- Writes Big and Num values as text, and reads them back.
--
-- Styles (by name or number):
--   0 full         every digit: 1234567
--   1 grouped      every digit, with commas: 1,234,567
--   2 suffix       a short-scale suffix: 1.23M (see notation.luau for the table); from
--                  1e306 on, scientific
--   3 scientific   1.23e6
--   4 engineering  the exponent a multiple of 3: 1.23e6, 12.3e6, 123e6
--   5 letter       letters for each power of 1,000: 1.23b (a = 1e3, z = 1e78, aa = 1e81)
-- digits is the number of significant digits (default 3, 1 to 30), except that digits
-- before the point are never dropped (123,456 at 2 digits is 123K). trim drops zeros at the
-- end of the fraction (1.50K becomes 1.5K). Rounding is half up (away from zero): on the
-- exact value of a Big, and on the decimal a Num stands for. Zero is "0" in every style.
-- Suffix and letter styles write a Big below 1,000 as it is, a Num below 1,000 with digits
-- significant digits (12.3), and a Num below 1 in scientific style. Full and grouped round a
-- Num to a whole number.

local Helpers = require("@lib_helpers/server/api")
local Big = require("./big")
local Num = require("./num")
local Notation = require("./notation")

local Format = {}

Format.STYLES = { "full", "grouped", "suffix", "scientific", "engineering", "letter" }
local STYLE_OF = {}
for i, name in Format.STYLES do
	STYLE_OF[name] = name
	STYLE_OF[i - 1] = name
end

Format.MAX_DIGITS = 30

local function fail(message: string)
	error(message, 0)
end

local function zeros(n: number): string
	return if n > 0 then string.rep("0", n) else ""
end

-- Exponents are numbers; past 2^50 (only a Num gets there) the arithmetic below goes
-- through Big, so an exponent one past 2^53 still prints exactly.
local BIG_EXPONENT = 2 ^ 50

local function addE(e: any, c: number): any
	if type(e) == "number" and math.abs(e) < BIG_EXPONENT then
		return e + c
	end
	return Big.add(e, c)
end

-- e = 3q + r with 0 <= r < 3
local function div3(e: any): (any, number)
	if type(e) == "number" and math.abs(e) < BIG_EXPONENT then
		local r = e % 3
		return (e - r) / 3, r
	end
	local q, r = Big.divmod(e, 3)
	return q, Big.tonumber(r)
end

local function exponentText(e: any): string
	if type(e) == "number" then
		return string.format("%.0f", e)
	end
	return Big.tostring(e)
end

-- digits (no leading zeros) rounded half up to s digits; returns the s digits and 1 when
-- rounding carried into a new first digit (999 -> 100), else 0
local function roundSig(d: string, s: number): (string, number)
	if #d <= s then
		return d .. zeros(s - #d), 0
	end
	local keep = string.sub(d, 1, s)
	if string.byte(d, s + 1) < 53 then
		return keep, 0
	end
	local bytes = { string.byte(keep, 1, s) }
	local i = s
	while i >= 1 and bytes[i] == 57 do
		bytes[i] = 48
		i -= 1
	end
	if i == 0 then
		return "1" .. zeros(s - 1), 1
	end
	bytes[i] += 1
	return string.char(table.unpack(bytes)), 0
end

local function trimmed(mant: string, trim: boolean): string
	if trim and string.find(mant, ".", 1, true) then
		mant = string.gsub(mant, "0+$", "")
		mant = string.gsub(mant, "%.$", "")
	end
	return mant
end

-- d split after intLen digits, padded with zeros: "123", 1 -> "1.23"
local function pointAfter(d: string, intLen: number): string
	if #d < intLen then
		d ..= zeros(intLen - #d)
	end
	if #d == intLen then
		return d
	end
	return string.sub(d, 1, intLen) .. "." .. string.sub(d, intLen + 1)
end

local function scientific(d: string, e: number, s: number, trim: boolean): string
	local k, carry = roundSig(d, s)
	return trimmed(pointAfter(k, 1), trim) .. "e" .. exponentText(addE(e, carry))
end

local function engineering(d: string, e: number, s: number, trim: boolean): string
	local _, r0 = div3(e)
	local k, carry = roundSig(d, math.max(s, r0 + 1))
	local q, r = div3(addE(e, carry))
	local e3 = if type(q) == "number" then q * 3 else Big.mul(q, 3)
	return trimmed(pointAfter(k, r + 1), trim) .. "e" .. exponentText(e3)
end

local function tiered(d: string, e: number, s: number, trim: boolean, letters: boolean): string
	local _, r0 = div3(e)
	local k, carry = roundSig(d, math.max(s, r0 + 1))
	local q, r = div3(addE(e, carry))
	local t = if type(q) == "number" then q else Big.tonumber(q)
	if not letters and t > Notation.LAST_SUFFIX_TIER then
		return scientific(d, e, s, trim)
	end
	local name = if letters then Notation.letters(t) else Notation.SUFFIXES[t]
	return trimmed(pointAfter(k, r + 1), trim) .. name
end

local function group(int: string): string
	local head = #int % 3
	if head == 0 then
		head = 3
	end
	local parts = { string.sub(int, 1, head) }
	for i = head + 1, #int, 3 do
		table.insert(parts, string.sub(int, i, i + 2))
	end
	return table.concat(parts, ",")
end

-- the whole-number digits of d * 10^(e - #d + 1), rounded half up
local function wholeDigits(d: string, e: number, max: number): string
	local intLen = e + 1
	if intLen <= 0 then
		return if intLen == 0 and string.byte(d, 1) >= 53 then "1" else "0"
	end
	if intLen > max then
		fail(string.format("Full style takes at most %s digits", Big.groupDigits(max)))
	end
	if #d <= intLen then
		return d .. zeros(intLen - #d)
	end
	local k, carry = roundSig(d, intLen)
	return k .. zeros(carry)
end

local function checkStyle(style: any): string
	if typeof(style) == "integer" then
		style = integer.tonumber(style)
	end
	if style == nil then
		return "suffix"
	end
	local name = STYLE_OF[style]
	if not name then
		fail("Style must be 0 to 5 or one of: " .. table.concat(Format.STYLES, ", "))
	end
	return name
end

local function checkDigits(digits: any): number
	if digits == nil then
		return 3
	end
	local n = Helpers.whole(digits, 1, Format.MAX_DIGITS)
	if not n then
		fail("Digits must be a whole number from 1 to " .. Format.MAX_DIGITS)
	end
	return n
end

-- Writes x (a Big, a Num, a number, or text in any notation) in a style. limits (see
-- Big.digitLimit) bounds the digits of text read and of the full and grouped styles.
function Format.format(x: any, style: any, digits: number?, trim: boolean?, limits: any?): string
	local name = checkStyle(style)
	local s = checkDigits(digits)
	local t = trim == true
	if type(x) == "string" then
		x = Format.parse(x, limits)
	elseif type(x) == "number" then
		x = Num.new(x)
	elseif typeof(x) == "integer" then
		x = Big.new(x, limits)
	end
	local exact = Big.isBig(x)
	if not exact and not Num.isNum(x) then
		fail("Cannot format a " .. typeof(x))
	end
	if (exact and Big.isZero(x)) or (not exact and Num.isZero(x)) then
		return "0"
	end
	local neg, d, e
	if exact then
		neg = Big.sign(x) < 0
		d = Big.tostring(Big.abs(x))
		e = #d - 1
	else
		local m, ex = Num.parts(x)
		neg = m < 0
		local first
		d, first = Num._mantissaDigits(m)
		e = ex + first
	end
	local sign = if neg then "-" else ""
	if name == "full" or name == "grouped" then
		local int = if exact then d else wholeDigits(d, e, Big.digitLimit(limits))
		if int == "0" then
			return "0"
		end
		return sign .. (if name == "grouped" then group(int) else int)
	elseif name == "scientific" then
		return sign .. scientific(d, e, s, t)
	elseif name == "engineering" then
		return sign .. engineering(d, e, s, t)
	end
	-- suffix and letter
	if exact and e < 3 then
		return sign .. d
	end
	if e < 0 then
		return sign .. scientific(d, e, s, t)
	end
	if e < 3 then
		local k, carry = roundSig(d, math.max(s, e + 1))
		local e2 = e + carry
		if e2 < 3 then
			return sign .. trimmed(pointAfter(k, e2 + 1), t)
		end
		d, e = k, e2
	end
	return sign .. tiered(d, e, s, t, name == "letter")
end

-- Reads text in any notation the formatter writes (and plain numbers). An integer written
-- in digits only, commas allowed ("1,234,567"), gives a Big; anything else ("1.5e300",
-- "2.5K", "4aa", "12.0") gives a Num. limits (see Big.digitLimit) bounds the digits of a Big.
function Format.parse(text: string, limits: any?): any
	local neg, digits, power, exact = Notation.read(text)
	if neg == nil then
		fail(digits)
	end
	-- an exact text has no exponent or suffix, so power holds its whole scale
	if exact then
		if digits == "" then
			return Big.ZERO
		end
		local max = Big.digitLimit(limits)
		if #digits + power > max then
			fail(string.format("Number has more than %s digits", Big.groupDigits(max)))
		end
		return Big.parse((if neg then "-" else "") .. digits .. zeros(power), 10, limits)
	end
	return Num.parse(text)
end

-- Reads text in any notation as an exact Big: "1.5K" is 1500. Raises an error when the
-- value is not a whole number. limits as for Format.parse.
function Format.parseBig(text: string, limits: any?): any
	local neg, digits, small, _, scale = Notation.read(text)
	if neg == nil then
		fail(digits)
	end
	if digits == "" then
		return Big.ZERO
	end
	local power = small + scale
	if power < 0 then
		fail("Not a whole number: " .. Helpers.snippet(text))
	end
	local max = Big.digitLimit(limits)
	if #digits + power > max then
		fail(string.format("Number has more than %s digits", Big.groupDigits(max)))
	end
	return Big.parse((if neg then "-" else "") .. digits .. zeros(power), 10, limits)
end

-- Whether text is written as an exact integer (digits only, commas allowed), the form the
-- gates treat as a Big.
function Format.isExactText(text: string): boolean
	local neg, _, _, exact = Notation.read(text)
	return neg ~= nil and exact == true
end

return Format
