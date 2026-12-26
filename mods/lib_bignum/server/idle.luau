--!nonstrict
-- Helpers for incremental and idle games, on Num values: the cost of buying levels of a
-- geometric upgrade, the most levels a balance buys, offline gains, and progress to a goal.
-- Every amount may be a Num, a Big, a number or text in any notation.

local Helpers = require("@lib_helpers/server/api")
local Num = require("./num")
local plain = Helpers.plain

local Idle = {}

local function fail(message: string)
	error(message, 0)
end

local function whole(x: any, what: string): number
	local n = Helpers.whole(x, 0)
	if not n then
		fail(what .. " must be a whole number, at least 0")
	end
	return n
end

local function rateOf(rate: any): number
	rate = plain(rate)
	if type(rate) ~= "number" or rate ~= rate or rate <= 0 or rate == math.huge then
		fail("Rate must be a number above 0")
	end
	return rate
end

-- e^t - 1 without losing the small part, for |t| < 0.5 (Kahan's method)
local function expm1(t: number): number
	local u = math.exp(t)
	if u == 1 then
		return t
	end
	return (u - 1) * t / math.log(u)
end

-- ln(1 + x) for small x (Kahan's method)
local function log1p(x: number): number
	local u = 1 + x
	if u == 1 then
		return x
	end
	return math.log(u) * x / (u - 1)
end

-- (rate^n - 1) / (rate - 1): the sum rate^0 + ... + rate^(n-1)
local function geometricSum(rate: number, n: number)
	if rate == 1 then
		return Num.new(n)
	end
	local t = n * math.log(rate)
	if math.abs(t) < 0.5 then
		return Num.new(expm1(t) / (rate - 1))
	end
	return Num.div(Num.sub(Num.pow(rate, n), 1), rate - 1)
end

-- The cost of buying n levels when owned are already bought: the level k costs
-- base * rate^k, so the sum is base * rate^owned * (rate^n - 1) / (rate - 1)
-- (base * n when rate is 1).
function Idle.cost(base: any, rate: any, owned: any, n: any): any
	base = Num.new(base)
	local r = rateOf(rate)
	local o = whole(owned, "Owned")
	local count = whole(n, "Count")
	if count == 0 then
		return Num.ZERO
	end
	local first = if o == 0 or r == 1 then base else Num.mul(base, Num.pow(r, o))
	return Num.mul(first, geometricSum(r, count))
end

-- The most levels money buys (a whole number), and what they cost, never more than money.
-- Rate must be at least 1. Past 2^53 levels the count is approximate.
function Idle.buyMax(base: any, rate: any, owned: any, money: any): (number, any)
	base, money = Num.new(base), Num.new(money)
	local r = rateOf(rate)
	if r < 1 then
		fail("Rate must be at least 1 for buy max")
	end
	local o = whole(owned, "Owned")
	if Num.sign(base) <= 0 then
		fail("Base must be above 0")
	end
	if Num.sign(money) <= 0 then
		return 0, Num.ZERO
	end
	local first = if o == 0 or r == 1 then base else Num.mul(base, Num.pow(r, o))
	local n
	if r == 1 then
		n = Num.tonumber(Num.floor(Num.div(money, base)))
	else
		-- money >= first * (r^n - 1) / (r - 1)  <=>  n <= ln(1 + x) / ln(r)
		local x = Num.div(Num.mul(money, r - 1), first)
		local l
		if Num.compare(x, 1e-3) < 0 then
			l = log1p(Num.tonumber(x))
		else
			l = Num.ln(Num.add(x, 1))
		end
		n = math.floor(l / math.log(r))
	end
	if n == math.huge then
		fail("Count out of range")
	end
	if n < 0 then
		n = 0
	end
	-- the estimate can be off by a little on either side
	if n < 2 ^ 50 then
		for _ = 1, 4 do
			if n > 0 and Num.compare(Idle.cost(base, r, o, n), money) > 0 then
				n -= 1
			elseif Num.compare(Idle.cost(base, r, o, n + 1), money) <= 0 then
				n += 1
			else
				break
			end
		end
	end
	-- a cost a rounding above money is money
	return n, Num.min(Idle.cost(base, r, o, n), money)
end

-- What perSecond makes over seconds, counting at most capSeconds when it is given.
function Idle.offline(perSecond: any, seconds: number, capSeconds: number?): any
	seconds, capSeconds = plain(seconds), plain(capSeconds)
	if type(seconds) ~= "number" or seconds ~= seconds or seconds < 0 or seconds == math.huge then
		fail("Seconds must be a number, at least 0")
	end
	local s = seconds
	if capSeconds ~= nil then
		if type(capSeconds) ~= "number" or capSeconds ~= capSeconds or capSeconds < 0 then
			fail("Cap must be a number, at least 0")
		end
		s = math.min(s, capSeconds)
	end
	return Num.mul(Num.new(perSecond), s)
end

-- How far value is toward goal, in percent from 0 to 100. goal must be above 0.
function Idle.percent(value: any, goal: any): number
	value, goal = Num.new(value), Num.new(goal)
	if Num.sign(goal) <= 0 then
		fail("Goal must be above 0")
	end
	if Num.sign(value) <= 0 then
		return 0
	end
	if Num.compare(value, goal) >= 0 then
		return 100
	end
	return math.clamp(Num.tonumber(Num.div(value, goal)) * 100, 0, 100)
end

return Idle
