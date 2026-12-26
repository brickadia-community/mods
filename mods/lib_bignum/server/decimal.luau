--!nonstrict
-- Exact decimals: a Big coefficient and a scale, the number of digits after the point, so
-- 12.50 is { coef = 1250, scale = 2 }. Add and subtract keep the larger scale, multiply
-- adds the scales, and divide and round take the scale and rounding mode they need.
-- Values never change once made.

local Helpers = require("@lib_helpers/server/api")
local Big = require("./big")
local Text = require("./text")

local Decimal = {}
-- The kind tag lets a value made before a hot reload of this file pass the checks of the
-- reloaded code, whose metatable is a new table.
local MT = { __index = Decimal, __kind = "lib_bignum.Decimal" }

local function hasKind(x: any): boolean
	local mt = getmetatable(x)
	return mt == MT or (type(mt) == "table" and rawget(mt, "__kind") == "lib_bignum.Decimal")
end

-- Most digits after the point, for calls that pass no limits of their own: the functions
-- that take a scale, and mul, take limits as their last argument, { maxScale = n }.
Decimal.MAX_SCALE = 1000

-- The rounding modes, as in Python's decimal module.
Decimal.MODES = {
	half_even = true, -- to the nearest; a tie goes to the even neighbor (banker's rounding)
	half_up = true, -- to the nearest; a tie goes away from zero
	half_down = true, -- to the nearest; a tie goes toward zero
	up = true, -- away from zero
	down = true, -- toward zero (truncate)
	ceiling = true, -- toward positive infinity
	floor = true, -- toward negative infinity
}

local function fail(message: string)
	error(message, 0)
end

-- Powers of ten up to 10^POW10_KEPT are kept; larger ones are made each time, so many
-- different large scales can't pile up in memory.
local POW10_KEPT = 64
local POW10 = {}
local function pow10(k: number)
	if k > POW10_KEPT then
		return Big.pow(10, k)
	end
	local p = POW10[k]
	if not p then
		p = Big.pow(10, k)
		POW10[k] = p
	end
	return p
end

local function maxScale(limits: any?): number
	return Big._limitOf(limits, "maxScale", Decimal.MAX_SCALE)
end

local function checkScale(scale: any, what: string?, limits: any?): number
	local max = maxScale(limits)
	local n = Helpers.whole(scale, 0, max)
	if not n then
		fail((what or "Scale") .. " must be a whole number from 0 to " .. Big.groupDigits(max))
	end
	return n
end

local function checkMode(mode: any): string
	if mode == nil then
		return "half_even"
	end
	if not Decimal.MODES[mode] then
		fail("Unknown rounding mode: " .. tostring(mode))
	end
	return mode
end

local function make(coef, scale: number)
	return setmetatable({ coef = coef, scale = scale }, MT)
end

-- n / d rounded to a whole number by mode, for d > 0
local function roundDiv(n, d, mode: string)
	local neg = Big.sign(n) < 0
	local q, r = Big.quotrem(Big.abs(n), d)
	if not Big.isZero(r) then
		local up
		if mode == "down" then
			up = false
		elseif mode == "up" then
			up = true
		elseif mode == "ceiling" then
			up = not neg
		elseif mode == "floor" then
			up = neg
		else
			local c = Big.compare(r + r, d)
			if c > 0 then
				up = true
			elseif c < 0 then
				up = false
			elseif mode == "half_up" then
				up = true
			elseif mode == "half_down" then
				up = false
			else
				up = not Big.isEven(q)
			end
		end
		if up then
			q = q + Big.ONE
		end
	end
	return if neg then -q else q
end

-- changes the scale, rounding when it drops digits
local function rescale(coef, from: number, to: number, mode: string)
	if to == from then
		return coef
	elseif to > from then
		return coef * pow10(to - from)
	end
	if from - to > Big.digits(coef) then
		-- below a tenth of the last digit kept: any part of a unit that small rounds the same,
		-- without the power of ten, which could have more digits than a Big may
		return roundDiv(Big.new(Big.sign(coef)), pow10(1), mode)
	end
	return roundDiv(coef, pow10(from - to), mode)
end

-- sign, digits and the scale they imply, from decimal text with an optional exponent
local function parseText(text: string)
	local s = Text.trim(text)
	local sign, rest = string.match(s, "^([+-]?)(.*)$")
	local int, frac, tail = string.match(rest :: string, "^(%d*)%.?(%d*)(.*)$")
	-- a second point lands in tail, which must then be an exponent
	if int == "" and frac == "" then
		return nil
	end
	local exp = 0
	if tail ~= "" then
		local e = string.match(tail :: string, "^[eE]([+-]?%d+)$")
		if not e then
			return nil
		end
		exp = tonumber(e) :: number
		if math.abs(exp) > 20000 then
			return nil
		end
	end
	return sign == "-", (int :: string) .. (frac :: string), #(frac :: string) - exp
end

local function fromText(text: string, scale: number?, mode: string, limits: any?)
	local neg, digits, sc = parseText(text)
	if neg == nil then
		fail("Not a decimal number: " .. Helpers.snippet(text))
	end
	local coef = Big.parse(digits, 10, limits)
	if neg then
		coef = -coef
	end
	if sc < 0 then
		coef = coef * pow10(-sc)
		sc = 0
	end
	local target = if scale ~= nil then scale else sc
	local max = maxScale(limits)
	if target > max then
		fail("Number has more than " .. Big.groupDigits(max) .. " digits after the point")
	end
	return make(rescale(coef, sc, target, mode), target)
end

-- Makes a Decimal from a Decimal, a Big, a number (its shortest decimal form) or text such
-- as "-12.50" or "1.5e3". With a scale, rounds to it by mode (default half_even).
function Decimal.new(x: any, scale: number?, mode: string?, limits: any?): any
	local m = checkMode(mode)
	if scale ~= nil then
		scale = checkScale(scale, nil, limits)
	end
	if hasKind(x) then
		if scale == nil then
			return x
		end
		return make(rescale(x.coef, x.scale, scale, m), scale)
	end
	if Big.isBig(x) then
		return make(x, 0):round(scale or 0, m, limits)
	end
	local t = type(x)
	if t == "number" then
		if x ~= x or x == math.huge or x == -math.huge then
			fail("Not a finite number: " .. tostring(x))
		end
		return fromText(tostring(x), scale, m, limits)
	elseif t == "string" then
		return fromText(x, scale, m, limits)
	elseif typeof(x) == "integer" then
		return fromText(tostring(x), scale, m, limits)
	end
	fail("Cannot make a Decimal from a " .. typeof(x))
	return nil
end

local new = Decimal.new

-- A Decimal of coef / 10^scale.
function Decimal.fromParts(coef: any, scale: number, limits: any?): any
	return make(Big.new(coef, limits), checkScale(scale, nil, limits))
end

function Decimal.isDecimal(x: any): boolean
	return hasKind(x)
end

-- Rounds to scale digits after the point (or pads with zeros), by mode.
function Decimal.round(a: any, scale: number, mode: string?, limits: any?): any
	a = new(a)
	scale = checkScale(scale, nil, limits)
	return make(rescale(a.coef, a.scale, scale, checkMode(mode)), scale)
end

local function aligned(a, b)
	a, b = new(a), new(b)
	if a.scale == b.scale then
		return a.coef, b.coef, a.scale
	end
	local s = math.max(a.scale, b.scale)
	return rescale(a.coef, a.scale, s, "down"), rescale(b.coef, b.scale, s, "down"), s
end

function Decimal.add(a: any, b: any): any
	local x, y, s = aligned(a, b)
	return make(x + y, s)
end

function Decimal.sub(a: any, b: any): any
	local x, y, s = aligned(a, b)
	return make(x - y, s)
end

-- The exact product; its scale is the sum of the scales.
function Decimal.mul(a: any, b: any, limits: any?): any
	a, b = new(a), new(b)
	local s = a.scale + b.scale
	local max = maxScale(limits)
	if s > max then
		fail(
			"Product has more than "
				.. Big.groupDigits(max)
				.. " digits after the point: round a factor first"
		)
	end
	return make(a.coef * b.coef, s)
end

-- a / b rounded to scale digits (default: the larger scale of a and b) by mode.
function Decimal.div(a: any, b: any, scale: number?, mode: string?, limits: any?): any
	a, b = new(a), new(b)
	local m = checkMode(mode)
	local s = if scale == nil then math.max(a.scale, b.scale) else checkScale(scale, nil, limits)
	if Big.isZero(b.coef) then
		fail("Division by zero")
	end
	local k = s - a.scale + b.scale
	local n, d = a.coef, Big.abs(b.coef)
	if Big.sign(b.coef) < 0 then
		n = -n
	end
	if k >= 0 then
		n = n * pow10(k)
	else
		d = d * pow10(-k)
	end
	return make(roundDiv(n, d, m), s)
end

function Decimal.compare(a: any, b: any): number
	local x, y = aligned(a, b)
	return Big.compare(x, y)
end

function Decimal.eq(a: any, b: any): boolean
	return Decimal.compare(a, b) == 0
end

function Decimal.min(a: any, b: any): any
	a, b = new(a), new(b)
	return if Decimal.compare(a, b) <= 0 then a else b
end

function Decimal.max(a: any, b: any): any
	a, b = new(a), new(b)
	return if Decimal.compare(a, b) >= 0 then a else b
end

function Decimal.neg(a: any): any
	a = new(a)
	return make(-a.coef, a.scale)
end

function Decimal.abs(a: any): any
	a = new(a)
	return make(Big.abs(a.coef), a.scale)
end

function Decimal.sign(a: any): number
	return Big.sign(new(a).coef)
end

function Decimal.isZero(a: any): boolean
	return Big.isZero(new(a).coef)
end

-- The digits, with exactly `scale` of them after the point: Decimal.new("1.5", 2) is "1.50".
function Decimal.tostring(a: any): string
	a = new(a)
	local digits = Big.tostring(Big.abs(a.coef))
	local sign = if Big.sign(a.coef) < 0 then "-" else ""
	if a.scale == 0 then
		return sign .. digits
	end
	if #digits <= a.scale then
		digits = string.rep("0", a.scale - #digits + 1) .. digits
	end
	local cut = #digits - a.scale
	return sign .. string.sub(digits, 1, cut) .. "." .. string.sub(digits, cut + 1)
end

-- The nearest double.
function Decimal.tonumber(a: any): number
	return tonumber(Decimal.tostring(a)) :: number
end

-- The whole part as a Big, rounded by mode (default down: toward zero).
function Decimal.toBig(a: any, mode: string?): any
	a = new(a)
	return rescale(a.coef, a.scale, 0, checkMode(mode or "down"))
end

MT.__add = Decimal.add
MT.__sub = Decimal.sub
MT.__mul = Decimal.mul
MT.__div = function(a, b)
	return Decimal.div(a, b)
end
MT.__unm = Decimal.neg
MT.__eq = function(a, b)
	return Decimal.compare(a, b) == 0
end
MT.__lt = function(a, b)
	return Decimal.compare(a, b) < 0
end
MT.__le = function(a, b)
	return Decimal.compare(a, b) <= 0
end
MT.__tostring = Decimal.tostring
MT.__concat = function(a, b)
	return (if type(a) == "string" then a else Decimal.tostring(a))
		.. (if type(b) == "string" then b else Decimal.tostring(b))
end

return Decimal
