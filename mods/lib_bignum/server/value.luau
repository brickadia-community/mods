--!nonstrict
-- Values as the gates see them: text in, text out. Text that is a whole number in digits
-- (commas allowed) is read as an exact Big; any other number text ("1.5e300", "2.5K",
-- "4aa", "12.5") as an approximate Num. When either input of an operation is approximate,
-- both are taken as Nums and the result is a Num.
--
-- A Big result is written as its digits, a Num as "<mantissa>e<exponent>" ("1.5e300"),
-- so gates can pass results on without losing anything.
--
-- Each function takes limits as its last argument (see Big.digitLimit); the gates pass
-- their own, so a mod changing Big.MAX_DIGITS doesn't change what a gate accepts.

local Big = require("./big")
local Num = require("./num")
local Format = require("./format")

local Value = {}

local function fail(message: string)
	error(message, 0)
end

-- Values never change, so the last texts read are kept: gates read the same Amount or
-- constant every tick. Cleared when it holds CACHE_SIZE texts; long texts are not kept.
local CACHE_SIZE = 512
local CACHE_BYTES = 64
local cache: { [string]: any } = {}
local cached = 0

-- text (or a Big, Num, number or integer) -> Big or Num
function Value.read(text: any, limits: any?): any
	if type(text) ~= "string" then
		if Big.isBig(text) or Num.isNum(text) then
			return text
		elseif typeof(text) == "integer" then
			return Big.new(text, limits)
		elseif type(text) == "number" then
			-- a whole number a double holds exactly is exact
			if text == math.floor(text) and math.abs(text) < 2 ^ 53 then
				return Big.new(text)
			end
			return Num.new(text)
		end
		fail("Not a number: " .. tostring(text))
	end
	-- a text this short holds at most CACHE_BYTES digits, which any limit that high allows
	local kept = #text <= CACHE_BYTES and Big.digitLimit(limits) >= CACHE_BYTES
	local x = if kept then cache[text] else nil
	if x then
		return x
	end
	x = Format.parse(text, limits)
	if kept then
		if cached >= CACHE_SIZE then
			table.clear(cache)
			cached = 0
		end
		cache[text] = x
		cached += 1
	end
	return x
end

function Value.text(x: any): string
	if Big.isBig(x) then
		return Big.tostring(x)
	end
	return Num.tostring(x)
end

function Value.isExact(x: any): boolean
	return Big.isBig(x)
end

-- the two values as Bigs when both are exact, else both as Nums
local function pair(a: any, b: any, limits: any?): (any, any, boolean)
	a, b = Value.read(a, limits), Value.read(b, limits)
	if Big.isBig(a) and Big.isBig(b) then
		return a, b, true
	end
	return Num.new(a), Num.new(b), false
end

function Value.add(a: any, b: any, limits: any?): any
	local x, y, exact = pair(a, b, limits)
	return if exact then Big.add(x, y, limits) else Num.add(x, y)
end

function Value.sub(a: any, b: any, limits: any?): any
	local x, y, exact = pair(a, b, limits)
	return if exact then Big.sub(x, y, limits) else Num.sub(x, y)
end

function Value.mul(a: any, b: any, limits: any?): any
	local x, y, exact = pair(a, b, limits)
	return if exact then Big.mul(x, y, limits) else Num.mul(x, y)
end

-- Quotient and remainder: rounded down (or toward zero with truncate) when both are exact;
-- the real quotient and a remainder of 0 when either is approximate.
function Value.divide(a: any, b: any, truncate: boolean?, limits: any?): (any, any)
	local x, y, exact = pair(a, b, limits)
	if exact then
		if truncate then
			return Big.quotrem(x, y, limits)
		end
		return Big.divmod(x, y, limits)
	end
	return Num.div(x, y), Num.ZERO
end

-- base ^ exponent, modulo modulus when it is given (exact values only)
function Value.power(base: any, exponent: any, modulus: any?, limits: any?): any
	local x, n = Value.read(base, limits), Value.read(exponent, limits)
	if modulus ~= nil and modulus ~= "" then
		local m = Value.read(modulus, limits)
		if not (Big.isBig(x) and Big.isBig(n) and Big.isBig(m)) then
			fail("A modulus takes exact whole numbers only")
		end
		return Big.powmod(x, n, m, limits)
	end
	if Big.isBig(x) and Big.isBig(n) and Big.sign(n) >= 0 then
		return Big.pow(x, n, limits)
	end
	return Num.pow(Num.new(x), Num.tonumber(Num.new(n)))
end

function Value.compare(a: any, b: any, limits: any?): number
	local x, y, exact = pair(a, b, limits)
	return if exact then Big.compare(x, y) else Num.compare(x, y)
end

function Value.tonumber(a: any, limits: any?): number
	local x = Value.read(a, limits)
	return if Big.isBig(x) then Big.tonumber(x) else Num.tonumber(x)
end

return Value
