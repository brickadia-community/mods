--!nonstrict
-- Approximate numbers for huge ranges, in the style of break_infinity.js: a double mantissa
-- m with 1 <= |m| < 10 (the sign is on the mantissa) and a whole exponent e held in a
-- double, for the value m * 10^e. Zero is m = 0, e = 0. |e| is at most 2^53, so values run
-- to about 1e9007199254740992; a result past that raises "Num out of range", and one
-- closer to zero than 1e-9007199254740992 becomes 0.
--
-- A Num stands for the decimal its text shows: the shortest decimal form of m (as tostring
-- gives it) times 10^e. floor, ceil, toBig and formatting use that decimal.
--
-- Error, as a fraction of the exact result: add, sub, mul, div and sqrt at most 1e-14
-- (add and sub of the larger operand); pow at most 1e-14 * max(1, |y|, |log10 result|), and
-- exp at most 1e-14 * max(1, |log10 result|);
-- log10 and ln at most 1e-14 * max(1, |result|) in absolute terms.

local Big = require("./big")
local Text = require("./text")
local Notation = require("./notation")

local Num = {}
-- The kind tag lets a value made before a hot reload of this file pass the checks of the
-- reloaded code, whose metatable is a new table.
local MT = { __index = Num, __kind = "lib_bignum.Num" }

local function hasKind(x: any): boolean
	local mt = getmetatable(x)
	return mt == MT or (type(mt) == "table" and rawget(mt, "__kind") == "lib_bignum.Num")
end

local LIMIT = 9007199254740992 -- 2^53
Num.MAX_EXPONENT = LIMIT

local floor = math.floor
local abs = math.abs
local sfmt = string.format

local LOG10E_HI = 0.4342944819032518
local LOG10E_LO = 1.098319650216765e-17
local LN10 = 2.302585092994046

local P10 = {}
for k = 0, 22 do
	P10[k] = tonumber("1e" .. k) :: number
end

local function fail(message: string)
	error(message, 0)
end

local function make(m: number, e: number)
	return setmetatable({ m = m, e = e }, MT)
end

local ZERO = make(0, 0)
local ONE = make(1, 0)
Num.ZERO = ZERO
Num.ONE = ONE

local function outOfRange()
	fail("Num out of range: past 1e" .. sfmt("%.0f", LIMIT))
end

-- x + y as s + err, both exact (Knuth's two-sum); err is not 0 only past 2^53
local function exactSum(x: number, y: number): (number, number)
	local s = x + y
	local bb = s - x
	return s, (x - (s - bb)) + (y - bb)
end

-- m * 10^(e1 + e2) as a normalized Num. The exponent sum is exact, so the range edges
-- at +-2^53 are exact too.
local function norm(m: number, e1: number, e2: number)
	if m == 0 then
		return ZERO
	end
	if m ~= m or m == math.huge or m == -math.huge then
		fail("Num result is not a finite number")
	end
	local k = 0
	local a = abs(m)
	if a >= 10 or a < 1 then
		k = floor(math.log10(a))
		if k > 0 then
			m = if k <= 22 then m / P10[k] else m / 10 ^ k
		elseif k < 0 then
			if k >= -22 then
				m *= P10[-k]
			elseif k >= -300 then
				m *= 10 ^ -k
			else
				-- 10^-k can be past the range of doubles here
				m = m * 1e300 * 10 ^ (-k - 300)
			end
		end
		while abs(m) >= 10 do
			m /= 10
			k += 1
		end
		while abs(m) < 1 do
			m *= 10
			k -= 1
		end
	end
	local s, err = exactSum(e1, e2)
	local e, err2 = exactSum(s, k + err)
	if err2 ~= 0 or e > LIMIT or e < -LIMIT then
		if e > 0 then
			outOfRange()
		end
		return ZERO
	end
	return make(m, e)
end

-- a Num from decimal digits (no leading zeros), the power of ten of the last digit, and
-- an extra power that may be large
local function fromDigits(neg: boolean, digits: string, power: number, scale: number?)
	if digits == "" then
		return ZERO
	end
	local head = string.sub(digits, 1, 25)
	local m = tonumber(string.sub(head, 1, 1) .. "." .. string.sub(head, 2)) :: number
	return norm(if neg then -m else m, scale or 0, power + #digits - 1)
end

-- Reads text in any notation (see Notation.read): "1.5e300", "2.5K", "4aa", "-1,234".
function Num.parse(text: string): any
	local neg, digits, power, _, scale = Notation.read(text)
	if neg == nil then
		fail(digits)
	end
	return fromDigits(neg, digits, power, scale)
end

-- the shortest decimal digits of |m| and the power of ten of the first one (0 or more)
local function mantissaDigits(m: number): (string, number)
	local s = tostring(abs(m))
	local int, frac, exp = string.match(s, "^(%d+)%.?(%d*)e?([+-]?%d*)$")
	local digits = (int :: string) .. (frac :: string)
	local first = #(int :: string) - 1 + (if exp ~= "" then tonumber(exp) :: number else 0)
	digits = string.match(digits, "^0*(%d-)0*$") :: string
	return digits, first
end

local function fromNumber(x: number)
	if x ~= x or x == math.huge or x == -math.huge then
		fail("Not a finite number: " .. tostring(x))
	end
	if x == 0 then
		return ZERO
	end
	-- tostring gives the shortest decimal that reads back to x
	return Num.parse(tostring(x))
end

function Num.fromBig(b: any): any
	b = Big.new(b)
	if Big.isZero(b) then
		return ZERO
	end
	local s = Big.tostring(Big.abs(b))
	local digits = Text.dropTrailingZeros(s)
	return fromDigits(Big.sign(b) < 0, digits, #s - #digits)
end

-- Makes a Num from a Num, a number, a Big, an integer, or text in any notation.
function Num.new(x: any): any
	if hasKind(x) then
		return x
	end
	local t = type(x)
	if t == "number" then
		return fromNumber(x)
	elseif t == "string" then
		return Num.parse(x)
	elseif Big.isBig(x) then
		return Num.fromBig(x)
	elseif typeof(x) == "integer" then
		return Num.parse(tostring(x))
	elseif t == "table" and x.coef and x.scale then
		return Num.parse(tostring(x))
	end
	fail("Cannot make a Num from a " .. typeof(x))
	return nil
end

local new = Num.new

-- an integer as a number; anything else as it is
local function plain(x: any): any
	return if typeof(x) == "integer" then integer.tonumber(x) else x
end

-- Makes a Num from a mantissa and an exponent, normalizing them: Num.fromParts(15, 2) is 1500.
function Num.fromParts(m: number, e: number): any
	m, e = plain(m), plain(e)
	-- an infinity equals its own floor, and norm would make it 0
	if e ~= floor(e) or e == math.huge or e == -math.huge then
		fail("Exponent must be a whole number")
	end
	return norm(m, e, 0)
end

function Num.isNum(x: any): boolean
	return hasKind(x)
end

---------------------------------------------------------------------------------------------
-- arithmetic

function Num.add(a: any, b: any): any
	a, b = new(a), new(b)
	if a.m == 0 then
		return b
	elseif b.m == 0 then
		return a
	end
	if a.e < b.e then
		a, b = b, a
	end
	local d = a.e - b.e
	if d > 17 then
		return a
	end
	-- Scaling the larger up keeps sums of whole numbers exact (1.024e3 - 1 is 1.023e3);
	-- norm's one division by a power of ten then rounds correctly.
	return norm(a.m * P10[d] + b.m, b.e, 0)
end

function Num.sub(a: any, b: any): any
	b = new(b)
	return Num.add(a, make(-b.m, b.e))
end

function Num.mul(a: any, b: any): any
	a, b = new(a), new(b)
	if a.m == 0 or b.m == 0 then
		return ZERO
	end
	return norm(a.m * b.m, a.e, b.e)
end

function Num.div(a: any, b: any): any
	a, b = new(a), new(b)
	if b.m == 0 then
		fail("Division by zero")
	end
	if a.m == 0 then
		return ZERO
	end
	return norm(a.m / b.m, a.e, -b.e)
end

function Num.neg(a: any): any
	a = new(a)
	if a.m == 0 then
		return a
	end
	return make(-a.m, a.e)
end

function Num.abs(a: any): any
	a = new(a)
	if a.m >= 0 then
		return a
	end
	return make(-a.m, a.e)
end

function Num.sign(a: any): number
	local m = new(a).m
	return if m > 0 then 1 elseif m < 0 then -1 else 0
end

function Num.isZero(a: any): boolean
	return new(a).m == 0
end

-- the exact product a * b as hi + lo (Dekker)
local SPLIT = 134217729
local function twoProduct(a: number, b: number): (number, number)
	local p = a * b
	local ca = SPLIT * a
	local ahi = ca - (ca - a)
	local alo = a - ahi
	local cb = SPLIT * b
	local bhi = cb - (cb - b)
	local blo = b - bhi
	local err = ((ahi * bhi - p) + ahi * blo + alo * bhi) + alo * blo
	return p, err
end

-- past this, twoProduct's split overflows
local HUGE_POWER = 1e300

-- 10^(hi + lo) for a sum known to near double precision
local function pow10(hi: number, lo: number, neg: boolean)
	local ei = floor(hi)
	local f = (hi - ei) + lo
	local fi = floor(f)
	f -= fi
	if ei > 2 * LIMIT then
		outOfRange()
	elseif ei < -2 * LIMIT then
		return ZERO
	end
	local m = 10 ^ f
	return norm(if neg then -m else m, ei, fi)
end

local function wholePower(a, n: number)
	local result = ONE
	local base = a
	while true do
		if n % 2 == 1 then
			result = Num.mul(result, base)
		end
		n = floor(n / 2)
		if n == 0 then
			break
		end
		base = Num.mul(base, base)
	end
	return result
end

-- a to the power y (a number). A negative a needs a whole y.
function Num.pow(a: any, y: any): any
	a = new(a)
	if type(y) ~= "number" then
		y = Num.tonumber(new(y))
	end
	if y ~= y then
		fail("Exponent is not a number")
	end
	if y == 0 then
		return ONE
	end
	if a.m == 0 then
		if y < 0 then
			fail("Division by zero")
		end
		return ZERO
	end
	local whole = y == floor(y)
	local neg = false
	if a.m < 0 then
		if not whole then
			fail("A negative base needs a whole exponent")
		end
		neg = abs(y) % 2 == 1
	end
	-- in the double range the platform's pow is exact for small whole powers (2^10 is 1024)
	if abs(a.e) < 300 then
		local lg = abs(y * (a.e + math.log10(abs(a.m))))
		if lg < 300 then
			local x = Num.tonumber(Num.abs(a))
			local r = x ^ y
			if r > 0 and r < math.huge then
				return fromNumber(if neg then -r else r)
			end
		end
	end
	if whole and abs(y) <= 1024 then
		-- a negative power starts from the reciprocal, so a result near 0 underflows
		-- to 0 instead of overflowing on the way
		local r = wholePower(if y < 0 then Num.div(ONE, Num.abs(a)) else Num.abs(a), abs(y))
		return if neg then Num.neg(r) else r
	end
	-- a power this large leaves the range for every base but 1 and -1, and twoProduct
	-- can't take it
	if abs(y) > HUGE_POWER then
		if a.e == 0 and abs(a.m) == 1 then
			return if neg then Num.neg(ONE) else ONE
		end
		if (y > 0) == (a.e >= 0) then
			outOfRange()
		end
		return ZERO
	end
	local hi, lo = twoProduct(y, a.e)
	return pow10(hi, lo + y * math.log10(abs(a.m)), neg)
end

-- e^x, for x a number (or a Num that fits in one).
function Num.exp(x: any): any
	if type(x) ~= "number" then
		x = Num.tonumber(new(x))
	end
	if x ~= x then
		fail("Exponent is not a number")
	end
	if x > HUGE_POWER then
		outOfRange()
	elseif x < -HUGE_POWER then
		return ZERO
	end
	local hi, lo = twoProduct(x, LOG10E_HI)
	return pow10(hi, lo + x * LOG10E_LO, false)
end

-- 10^x, for x a number.
function Num.pow10(x: number): any
	x = plain(x)
	if x ~= x or x == math.huge or x == -math.huge then
		if x == -math.huge then
			return ZERO
		end
		fail("Exponent is not a finite number")
	end
	return pow10(x, 0, false)
end

function Num.sqrt(a: any): any
	a = new(a)
	if a.m < 0 then
		fail("Square root of a negative number")
	end
	if a.m == 0 then
		return ZERO
	end
	if a.e % 2 == 0 then
		return norm(math.sqrt(a.m), a.e / 2, 0)
	end
	return norm(math.sqrt(a.m * 10), (a.e - 1) / 2, 0)
end

-- The base-10 logarithm, as a number. a must be above 0.
function Num.log10(a: any): number
	a = new(a)
	if a.m <= 0 then
		fail("Logarithm of zero or a negative number")
	end
	return a.e + math.log10(a.m)
end

-- The natural logarithm, as a number.
function Num.ln(a: any): number
	a = new(a)
	if a.m <= 0 then
		fail("Logarithm of zero or a negative number")
	end
	-- e * ln 10 + ln m keeps the small terms when e is 0
	return a.e * LN10 + math.log(a.m)
end

-- The logarithm in a base (a number or Num above 0, not 1), as a number.
function Num.log(a: any, base: any): number
	local lb = Num.log10(base)
	if lb == 0 then
		fail("Logarithm base must not be 1")
	end
	return Num.log10(a) / lb
end

-- integer and fraction digits of the decimal a stands for, when e < 17
local function splitDigits(a)
	local digits, first = mantissaDigits(a.m)
	local intLen = a.e + first + 1
	if intLen <= 0 then
		return "", digits ~= ""
	end
	if #digits <= intLen then
		return digits .. string.rep("0", intLen - #digits), false
	end
	return string.sub(digits, 1, intLen), true
end

-- a Num from the digits of a whole number, leading zeros allowed
local function fromInt(neg: boolean, int: string)
	local d = string.match(int, "^0*(%d-)$") :: string
	local core = Text.dropTrailingZeros(d)
	return fromDigits(neg, core, #d - #core)
end

-- "319" -> "320", "99" -> "100"
local function increment(int: string): string
	local bytes = { string.byte(int, 1, #int) }
	local i = #bytes
	while i >= 1 and bytes[i] == 57 do
		bytes[i] = 48
		i -= 1
	end
	if i == 0 then
		return "1" .. string.char(table.unpack(bytes))
	end
	bytes[i] += 1
	return string.char(table.unpack(bytes))
end

-- a without its fraction, moved one away from zero when up is set and there was a fraction
local function rounded(a, up: boolean)
	if a.m == 0 or a.e >= 17 then
		return a
	end
	local int, hasFrac = splitDigits(a)
	if hasFrac and up then
		int = increment(if int == "" then "0" else int)
	end
	return fromInt(a.m < 0, int)
end

-- The largest whole number at most a.
function Num.floor(a: any): any
	a = new(a)
	return rounded(a, a.m < 0)
end

-- The smallest whole number at least a.
function Num.ceil(a: any): any
	a = new(a)
	return rounded(a, a.m > 0)
end

-- a with its fraction dropped (toward zero).
function Num.trunc(a: any): any
	return rounded(new(a), false)
end

function Num.compare(a: any, b: any): number
	a, b = new(a), new(b)
	local sa, sb = Num.sign(a), Num.sign(b)
	if sa ~= sb then
		return if sa < sb then -1 else 1
	end
	if sa == 0 then
		return 0
	end
	local c
	if a.e ~= b.e then
		c = if a.e < b.e then -1 else 1
	elseif a.m == b.m then
		return 0
	else
		return if a.m < b.m then -1 else 1
	end
	return if sa < 0 then -c else c
end

function Num.eq(a: any, b: any): boolean
	return Num.compare(a, b) == 0
end

function Num.min(a: any, b: any): any
	a, b = new(a), new(b)
	return if Num.compare(a, b) <= 0 then a else b
end

function Num.max(a: any, b: any): any
	a, b = new(a), new(b)
	return if Num.compare(a, b) >= 0 then a else b
end

-- a kept within [low, high].
function Num.clamp(a: any, low: any, high: any): any
	a, low, high = new(a), new(low), new(high)
	if Num.compare(low, high) > 0 then
		fail("Clamp needs low at most high")
	end
	return Num.min(Num.max(a, low), high)
end

---------------------------------------------------------------------------------------------
-- conversions and text

-- The nearest double: an infinity past the largest double, 0 below the smallest.
function Num.tonumber(a: any): number
	a = new(a)
	if a.m == 0 then
		return 0
	end
	if a.e > 308 then
		return if a.m < 0 then -math.huge else math.huge
	elseif a.e < -330 then
		return 0
	end
	return tonumber(tostring(a.m) .. "e" .. sfmt("%.0f", a.e)) :: number
end

-- The whole part (toward zero) as a Big. Past the digit limit (see Big.digitLimit) it
-- raises an error.
function Num.toBig(a: any, limits: any?): any
	a = new(a)
	if a.m == 0 or a.e < 0 then
		return Big.ZERO
	end
	local max = Big.digitLimit(limits)
	if a.e + 1 > max then
		fail(sfmt("Result has more than %s digits", Big.groupDigits(max)))
	end
	local int = splitDigits(a)
	return Big.parse((if a.m < 0 then "-" else "") .. int, 10, limits)
end

-- The mantissa and the exponent.
function Num.parts(a: any): (number, number)
	a = new(a)
	return a.m, a.e
end

-- The text form that reads back to the same Num: "1.5e300", "-2e-7", "0".
function Num.tostring(a: any): string
	a = new(a)
	if a.m == 0 then
		return "0"
	end
	return tostring(a.m) .. "e" .. sfmt("%.0f", a.e)
end

-- Formats a with Format.format (see format.luau).
function Num.format(a: any, style: any, digits: number?, trim: boolean?, limits: any?): string
	return require("./format").format(new(a), style, digits, trim, limits)
end

Num._mantissaDigits = mantissaDigits

MT.__add = Num.add
MT.__sub = Num.sub
MT.__mul = Num.mul
MT.__div = Num.div
MT.__pow = Num.pow
MT.__unm = Num.neg
MT.__eq = function(a, b)
	return Num.compare(a, b) == 0
end
MT.__lt = function(a, b)
	return Num.compare(a, b) < 0
end
MT.__le = function(a, b)
	return Num.compare(a, b) <= 0
end
MT.__tostring = Num.tostring
MT.__concat = function(a, b)
	return (if type(a) == "string" then a else Num.tostring(a))
		.. (if type(b) == "string" then b else Num.tostring(b))
end

return Num
