--!nonstrict
-- Exact integers. A value is a table: `neg` (whether it is below zero) and its magnitude as
-- little-endian limbs in base 10^7 at indices 1..n, held in doubles. Zero has no limbs.
-- Values never change once made.
--
-- A limb product is below 10^14, so up to 90 of them add up exactly in a double; the
-- schoolbook multiply carries every 80 rows. Karatsuba takes over when both factors have
-- at least KARATSUBA_LIMBS limbs.

local Helpers = require("@lib_helpers/server/api")
local Slice = require("./slice")
local Text = require("./text")

local Big = {}
-- The kind tag lets a value made before a hot reload of this file pass the checks of the
-- reloaded code, whose metatable is a new table.
local MT = { __index = Big, __kind = "lib_bignum.Big" }

local function hasKind(x: any): boolean
	local mt = getmetatable(x)
	return mt == MT or (type(mt) == "table" and rawget(mt, "__kind") == "lib_bignum.Big")
end

local BASE = 10000000
local LOG_BASE = 7

-- Most decimal digits a value may have, for calls that pass no limits of their own (see
-- Big.digitLimit). The gates keep their own limits, so changing this changes only such calls.
Big.MAX_DIGITS = 10000
-- Most decimal digits of the modulus and the exponent of powmod, for calls that pass no
-- limits: at 300 the slowest takes 0.2 s, at 500 0.9 s. The Big Power gate spreads that
-- time over ticks.
Big.MAX_POWMOD_DIGITS = 300
-- Both factors need at least this many limbs (7 digits each) for Karatsuba, which also
-- multiplies pieces this small by schoolbook. Measured: even at 448 digits, and 2.4 times
-- as fast at 5,376.
Big.KARATSUBA_LIMBS = 64

local floor = math.floor
local whole = Helpers.whole
local tcreate = table.create
local sfmt = string.format
local sbyte = string.byte
local ssub = string.sub
local check = Slice.check

local function fail(message: string)
	error(message, 0)
end

local function trim(m)
	local n = #m
	while n > 0 and m[n] == 0 do
		m[n] = nil
		n -= 1
	end
	return m
end

-- a value from a trimmed magnitude (the table becomes the value)
local function wrap(m, neg: boolean)
	m.neg = neg and #m > 0
	return setmetatable(m, MT)
end

local function copyMag(a)
	local n = #a
	local r = tcreate(n)
	for i = 1, n do
		r[i] = a[i]
	end
	return r
end

local function digitsOfLimb(x: number): number
	if x >= 1000000 then
		return 7
	elseif x >= 100000 then
		return 6
	elseif x >= 10000 then
		return 5
	elseif x >= 1000 then
		return 4
	elseif x >= 100 then
		return 3
	elseif x >= 10 then
		return 2
	end
	return 1
end

local function digitsOfMag(m): number
	local n = #m
	if n == 0 then
		return 1
	end
	return (n - 1) * LOG_BASE + digitsOfLimb(m[n])
end

-- 10000 -> "10,000", for messages
function Big.groupDigits(n: number): string
	local s = sfmt("%d", n)
	local out = string.reverse((string.gsub(string.reverse(s), "(%d%d%d)", "%1,")))
	if ssub(out, 1, 1) == "," then
		out = ssub(out, 2)
	end
	return out
end

-- A limit from a call's limits table, else the default; nil limits means every default.
local function limitOf(limits: any, key: string, default: number): number
	if limits == nil then
		return default
	end
	if type(limits) ~= "table" then
		fail("Limits must be a table, such as { maxDigits = 20000 }")
	end
	local raw = limits[key]
	if raw == nil then
		return default
	end
	-- every cached Value.read checks a limit, so a plain number skips the call
	if type(raw) == "number" and raw >= 1 and raw % 1 == 0 then
		return raw
	end
	local n = whole(raw, 1)
	if not n then
		fail(key .. " must be a whole number of at least 1")
	end
	return n
end

-- The most digits a value may have in a call given limits: limits.maxDigits, else
-- Big.MAX_DIGITS. Functions that can make a long value take limits as their last
-- argument: Big.new, Big.parse, Big.add, Big.sub, Big.mul, Big.pow, Big.powmod and the
-- division functions.
function Big.digitLimit(limits: any): number
	return limitOf(limits, "maxDigits", Big.MAX_DIGITS)
end

-- The most digits of powmod's modulus and exponent given limits: limits.maxPowmodDigits,
-- else Big.MAX_POWMOD_DIGITS.
function Big.powmodLimit(limits: any): number
	return limitOf(limits, "maxPowmodDigits", Big.MAX_POWMOD_DIGITS)
end

Big._limitOf = limitOf

local function tooBig(max: number)
	fail(sfmt("Result has more than %s digits", Big.groupDigits(max)))
end

local function checkMag(m, max: number)
	if #m * LOG_BASE > max and digitsOfMag(m) > max then
		tooBig(max)
	end
	return m
end

local function cmpMag(a, b): number
	local na, nb = #a, #b
	if na ~= nb then
		return if na < nb then -1 else 1
	end
	for i = na, 1, -1 do
		local x, y = a[i], b[i]
		if x ~= y then
			return if x < y then -1 else 1
		end
	end
	return 0
end

local function addMag(a, b)
	if #a < #b then
		a, b = b, a
	end
	local na, nb = #a, #b
	local r = tcreate(na + 1)
	local carry = 0
	for i = 1, nb do
		local v = a[i] + b[i] + carry
		if v >= BASE then
			r[i] = v - BASE
			carry = 1
		else
			r[i] = v
			carry = 0
		end
	end
	for i = nb + 1, na do
		local v = a[i] + carry
		if v >= BASE then
			r[i] = v - BASE
			carry = 1
		else
			r[i] = v
			carry = 0
		end
	end
	if carry > 0 then
		r[na + 1] = carry
	end
	return r
end

-- a - b for a >= b
local function subMag(a, b)
	local na, nb = #a, #b
	local r = tcreate(na)
	local borrow = 0
	for i = 1, nb do
		local v = a[i] - b[i] - borrow
		if v < 0 then
			r[i] = v + BASE
			borrow = 1
		else
			r[i] = v
			borrow = 0
		end
	end
	for i = nb + 1, na do
		local v = a[i] - borrow
		if v < 0 then
			r[i] = v + BASE
			borrow = 1
		else
			r[i] = v
			borrow = 0
		end
	end
	return trim(r)
end

-- carries every cell of r[1..n] into the next one; cells may hold up to 2^53
local function carryPass(r, n: number)
	local carry = 0
	for k = 1, n do
		local v = r[k] + carry
		if v >= BASE then
			carry = floor(v / BASE)
			v -= carry * BASE
			if v < 0 then
				v += BASE
				carry -= 1
			elseif v >= BASE then
				v -= BASE
				carry += 1
			end
		else
			carry = 0
		end
		r[k] = v
	end
end

local function mulSchool(a, b)
	local na, nb = #a, #b
	if na == 0 or nb == 0 then
		return {}
	end
	if na < nb then
		a, b, na, nb = b, a, nb, na
	end
	local n = na + nb
	local r = tcreate(n, 0)
	local rows = 0
	for i = 1, nb do
		local x = b[i]
		if x ~= 0 then
			local k = i - 1
			for j = 1, na do
				r[k + j] += x * a[j]
			end
			rows += 1
			if rows == 80 then
				carryPass(r, n)
				rows = 0
			end
			check()
		end
	end
	carryPass(r, n)
	return trim(r)
end

local function sliceMag(a, from: number, to: number)
	local r = tcreate(to - from + 1)
	local k = 0
	for i = from, to do
		k += 1
		r[k] = a[i]
	end
	return trim(r)
end

-- r[off + i] += x[i] with carries; r is long enough for the sum
local function addInto(r, x, off: number)
	local carry = 0
	local nx = #x
	for i = 1, nx do
		local v = r[off + i] + x[i] + carry
		if v >= BASE then
			r[off + i] = v - BASE
			carry = 1
		else
			r[off + i] = v
			carry = 0
		end
	end
	local k = off + nx + 1
	while carry > 0 do
		local v = r[k] + carry
		if v >= BASE then
			r[k] = v - BASE
		else
			r[k] = v
			carry = 0
		end
		k += 1
	end
end

local function mulKaratsuba(a, b, limit: number)
	local na, nb = #a, #b
	if na < nb then
		a, b, na, nb = b, a, nb, na
	end
	if nb < limit then
		return mulSchool(a, b)
	end
	if 2 * nb <= na then
		local r = tcreate(na + nb, 0)
		for s = 1, na, nb do
			local e = math.min(s + nb - 1, na)
			addInto(r, mulKaratsuba(sliceMag(a, s, e), b, limit), s - 1)
		end
		return trim(r)
	end
	local m = floor(na / 2)
	local a0, a1 = sliceMag(a, 1, m), sliceMag(a, m + 1, na)
	local b0, b1 = sliceMag(b, 1, m), sliceMag(b, m + 1, nb)
	local z0 = mulKaratsuba(a0, b0, limit)
	local z2 = mulKaratsuba(a1, b1, limit)
	local z1 = mulKaratsuba(addMag(a0, a1), addMag(b0, b1), limit)
	z1 = subMag(subMag(z1, z0), z2)
	local r = tcreate(na + nb + 1, 0)
	addInto(r, z0, 0)
	addInto(r, z1, m)
	addInto(r, z2, 2 * m)
	return trim(r)
end

local function mulMag(a, b)
	if #a >= Big.KARATSUBA_LIMBS and #b >= Big.KARATSUBA_LIMBS then
		return mulKaratsuba(a, b, Big.KARATSUBA_LIMBS)
	end
	return mulSchool(a, b)
end

-- a * f + add for 0 <= f, add < 9e8
local function mulSmall(a, f: number, add: number?)
	local n = #a
	local r = tcreate(n + 1)
	local carry = add or 0
	for i = 1, n do
		local v = a[i] * f + carry
		carry = floor(v / BASE)
		local lo = v - carry * BASE
		if lo < 0 then
			lo += BASE
			carry -= 1
		elseif lo >= BASE then
			lo -= BASE
			carry += 1
		end
		r[i] = lo
	end
	local k = n + 1
	while carry > 0 do
		local hi = carry % BASE
		r[k] = hi
		carry = (carry - hi) / BASE
		k += 1
	end
	return trim(r)
end

-- a // d and a % d for 0 < d < 9e8
local function divSmall(a, d: number)
	local n = #a
	local q = tcreate(n, 0)
	local r = 0
	for i = n, 1, -1 do
		local v = r * BASE + a[i]
		local qi = floor(v / d)
		r = v - qi * d
		if r < 0 then
			qi -= 1
			r += d
		elseif r >= d then
			qi += 1
			r -= d
		end
		q[i] = qi
	end
	return trim(q), r
end

-- quotient and remainder of magnitudes (Knuth's algorithm D), b not zero
local function divMag(a, b)
	local c = cmpMag(a, b)
	if c < 0 then
		return {}, copyMag(a)
	elseif c == 0 then
		return { 1 }, {}
	end
	local nb = #b
	if nb == 1 then
		local q, r = divSmall(a, b[1])
		return q, if r == 0 then {} else { r }
	end
	local na = #a
	local f = floor(BASE / (b[nb] + 1))
	local u, v
	if f > 1 then
		u, v = mulSmall(a, f), mulSmall(b, f)
	else
		u, v = copyMag(a), copyMag(b)
	end
	if #u == na then
		u[na + 1] = 0
	end
	local n = nb
	local m = na - nb
	local q = tcreate(m + 1, 0)
	local vtop, vnext = v[n], v[n - 1]
	for j = m, 0, -1 do
		check()
		local num = u[j + n + 1] * BASE + u[j + n]
		local qhat = floor(num / vtop)
		local rhat = num - qhat * vtop
		if rhat < 0 then
			qhat -= 1
			rhat += vtop
		end
		while qhat >= BASE or qhat * vnext > rhat * BASE + u[j + n - 1] do
			qhat -= 1
			rhat += vtop
			if rhat >= BASE then
				break
			end
		end
		if qhat > 0 then
			local borrow, carry = 0, 0
			for i = 1, n do
				local p = qhat * v[i] + carry
				carry = floor(p / BASE)
				local lo = p - carry * BASE
				if lo < 0 then
					lo += BASE
					carry -= 1
				end
				local t = u[j + i] - lo - borrow
				if t < 0 then
					t += BASE
					borrow = 1
				else
					borrow = 0
				end
				u[j + i] = t
			end
			local t = u[j + n + 1] - carry - borrow
			if t < 0 then
				qhat -= 1
				local cy = 0
				for i = 1, n do
					local s = u[j + i] + v[i] + cy
					if s >= BASE then
						s -= BASE
						cy = 1
					else
						cy = 0
					end
					u[j + i] = s
				end
				t += cy
			end
			u[j + n + 1] = t
		end
		q[j + 1] = qhat
	end
	local r = tcreate(n)
	for i = 1, n do
		r[i] = u[i]
	end
	trim(r)
	if f > 1 then
		r = divSmall(r, f)
	end
	return trim(q), r
end

-- signed sum of (am, aneg) and (bm, bneg)
local function addSigned(am, aneg: boolean, bm, bneg: boolean, max: number)
	if aneg == bneg then
		return wrap(checkMag(addMag(am, bm), max), aneg)
	end
	local c = cmpMag(am, bm)
	if c == 0 then
		return wrap({}, false)
	elseif c > 0 then
		return wrap(subMag(am, bm), aneg)
	end
	return wrap(subMag(bm, am), bneg)
end

local ONE

---------------------------------------------------------------------------------------------
-- making values

local DIGITS = "0123456789abcdefghijklmnopqrstuvwxyz"

local function digitValue(byte: number): number
	if byte >= 48 and byte <= 57 then
		return byte - 48
	elseif byte >= 97 and byte <= 122 then
		return byte - 87
	elseif byte >= 65 and byte <= 90 then
		return byte - 55
	end
	return 99
end

-- the largest power of base below 9e8, and how many digits it holds
local CHUNK = {}
for base = 2, 36 do
	local p, k = base, 1
	while p * base < 9e8 do
		p *= base
		k += 1
	end
	CHUNK[base] = { p, k }
end

local snippet = Helpers.snippet

local function checkBase(base: any): number
	if base == nil then
		return 10
	end
	local b = whole(base, 2, 36)
	if not b then
		fail("Base must be a whole number from 2 to 36")
	end
	return b
end

local function tooManyDigits(max: number)
	fail(sfmt("Number has more than %s digits", Big.groupDigits(max)))
end

-- Parses an integer written in base 2 to 36: an optional sign, then one or more digits
-- (letters in either case), with spaces allowed around it.
function Big.parse(text: string, base: number?, limits: any?): any
	local b = checkBase(base)
	local max = Big.digitLimit(limits)
	if type(text) ~= "string" then
		fail("Big.parse needs a string")
	end
	local s = Text.trim(text)
	local neg = false
	local first = sbyte(s, 1)
	if first == 45 or first == 43 then
		neg = first == 45
		s = ssub(s, 2)
	end
	local len = #s
	if len == 0 then
		fail("Not a number in base " .. b .. ": " .. snippet(text))
	end
	if b == 10 then
		if string.find(s, "%D") then
			fail("Not a number in base 10: " .. snippet(text))
		end
		-- leading zeros don't count toward the digit cap
		local lead = string.find(s, "[1-9]")
		if not lead then
			return wrap({}, false)
		end
		s = ssub(s, lead)
		len = #s
		if len > max then
			tooManyDigits(max)
		end
		local n = floor((len + LOG_BASE - 1) / LOG_BASE)
		local m = tcreate(n)
		local stop = len
		for i = 1, n do
			local start = math.max(stop - LOG_BASE + 1, 1)
			m[i] = tonumber(ssub(s, start, stop)) :: number
			stop = start - 1
		end
		return wrap(trim(m), neg)
	end
	for i = 1, len do
		if digitValue(sbyte(s, i)) >= b then
			fail("Not a number in base " .. b .. ": " .. snippet(text))
		end
	end
	local lead = string.find(s, "[^0]")
	if not lead then
		return wrap({}, false)
	end
	s = ssub(s, lead)
	len = #s
	-- the value is at least b^(len-1), so this bounds the work before it starts
	if (len - 1) * math.log10(b) >= max then
		tooManyDigits(max)
	end
	local chunk = CHUNK[b]
	local p, k = chunk[1], chunk[2]
	local m = {}
	local pos = 1
	local take = len % k
	if take == 0 then
		take = k
	end
	while pos <= len do
		local stop = pos + take - 1
		local v = 0
		for i = pos, stop do
			v = v * b + digitValue(sbyte(s, i))
		end
		m = mulSmall(m, if pos == 1 then 1 else p, v)
		pos = stop + 1
		take = k
		check()
	end
	if digitsOfMag(m) > max then
		tooManyDigits(max)
	end
	return wrap(m, neg)
end

local function fromNumber(x: number, limits: any?)
	if x ~= x or x == math.huge or x == -math.huge then
		fail("Not a finite number: " .. tostring(x))
	end
	if x ~= floor(x) then
		fail("Not a whole number: " .. tostring(x))
	end
	if x > -BASE and x < BASE then
		if x == 0 then
			return wrap({}, false)
		end
		return wrap({ math.abs(x) }, x < 0)
	end
	return Big.parse(sfmt("%.0f", x), 10, limits)
end

-- Makes a Big from a Big, a whole number, an integer, or a decimal string.
function Big.new(x: any, limits: any?): any
	if hasKind(x) then
		return x
	end
	local t = type(x)
	if t == "number" then
		return fromNumber(x, limits)
	elseif t == "string" then
		return Big.parse(x, 10, limits)
	elseif typeof(x) == "integer" then
		return Big.parse(tostring(x), 10, limits)
	end
	fail("Cannot make a Big from a " .. typeof(x))
	return nil
end

local new = Big.new

function Big.isBig(x: any): boolean
	return hasKind(x)
end

---------------------------------------------------------------------------------------------
-- arithmetic

function Big.add(a: any, b: any, limits: any?): any
	a, b = new(a, limits), new(b, limits)
	return addSigned(a, a.neg, b, b.neg, Big.digitLimit(limits))
end

function Big.sub(a: any, b: any, limits: any?): any
	a, b = new(a, limits), new(b, limits)
	return addSigned(a, a.neg, b, not b.neg, Big.digitLimit(limits))
end

function Big.mul(a: any, b: any, limits: any?): any
	a, b = new(a, limits), new(b, limits)
	local max = Big.digitLimit(limits)
	if #a == 0 or #b == 0 then
		return wrap({}, false)
	end
	if digitsOfMag(a) + digitsOfMag(b) - 1 > max then
		tooBig(max)
	end
	return wrap(checkMag(mulMag(a, b), max), a.neg ~= b.neg)
end

local function divCore(a, b, floored: boolean, limits: any?)
	a, b = new(a, limits), new(b, limits)
	if #b == 0 then
		fail("Division by zero")
	end
	local qm, rm = divMag(a, b)
	local q = wrap(qm, a.neg ~= b.neg)
	local r = wrap(rm, a.neg)
	if floored and #rm > 0 and a.neg ~= b.neg then
		local max = Big.digitLimit(limits)
		q = addSigned(q, q.neg, ONE, true, max)
		r = addSigned(r, r.neg, b, b.neg, max)
	end
	return q, r
end

-- Floor division: the quotient rounded down, the remainder with the divisor's sign.
function Big.divmod(a: any, b: any, limits: any?): (any, any)
	return divCore(a, b, true, limits)
end

function Big.div(a: any, b: any, limits: any?): any
	return (divCore(a, b, true, limits))
end

function Big.mod(a: any, b: any, limits: any?): any
	local _, r = divCore(a, b, true, limits)
	return r
end

-- Truncating division: the quotient rounded toward zero, the remainder with the dividend's sign.
function Big.quotrem(a: any, b: any, limits: any?): (any, any)
	return divCore(a, b, false, limits)
end

function Big.quot(a: any, b: any, limits: any?): any
	return (divCore(a, b, false, limits))
end

function Big.rem(a: any, b: any, limits: any?): any
	local _, r = divCore(a, b, false, limits)
	return r
end

function Big.neg(a: any): any
	a = new(a)
	return wrap(copyMag(a), not a.neg)
end

function Big.abs(a: any): any
	a = new(a)
	if not a.neg then
		return a
	end
	return wrap(copyMag(a), false)
end

function Big.sign(a: any): number
	a = new(a)
	if #a == 0 then
		return 0
	end
	return if a.neg then -1 else 1
end

function Big.isZero(a: any): boolean
	return #new(a) == 0
end

function Big.isEven(a: any): boolean
	a = new(a)
	return #a == 0 or a[1] % 2 == 0
end

-- How many decimal digits |a| has (1 for zero).
function Big.digits(a: any): number
	return digitsOfMag(new(a))
end

function Big.compare(a: any, b: any): number
	a, b = new(a), new(b)
	if a.neg ~= b.neg then
		return if a.neg then -1 else 1
	end
	local c = cmpMag(a, b)
	if c == 0 then
		return 0
	end
	return if a.neg then -c else c
end

function Big.eq(a: any, b: any): boolean
	return Big.compare(a, b) == 0
end

function Big.min(a: any, b: any): any
	a, b = new(a), new(b)
	return if Big.compare(a, b) <= 0 then a else b
end

function Big.max(a: any, b: any): any
	a, b = new(a), new(b)
	return if Big.compare(a, b) >= 0 then a else b
end

-- The exponent as a number (an infinity past 3 limbs, inexact past 2^53), and whether it
-- is odd, which a number that large can't tell.
local function exponentOf(e: any): (number, boolean)
	if typeof(e) == "integer" then
		return integer.tonumber(e), integer.rem(e, integer.create(2)) ~= integer.create(0)
	end
	if type(e) == "number" then
		-- an infinity equals its own floor but has no parity
		if e ~= floor(e) or e ~= e or e == math.huge or e == -math.huge then
			fail("Exponent must be a whole number")
		end
		return e, e % 2 == 1
	end
	local b = new(e)
	-- BASE is even, so the lowest limb has the exponent's parity
	local odd = #b > 0 and b[1] % 2 == 1
	if #b > 3 then
		return if b.neg then -math.huge else math.huge, odd
	end
	local v = 0
	for i = #b, 1, -1 do
		v = v * BASE + b[i]
	end
	return if b.neg then -v else v, odd
end

-- a to the power e (a whole number, at least 0).
function Big.pow(a: any, e: any, limits: any?): any
	a = new(a, limits)
	local max = Big.digitLimit(limits)
	local n, odd = exponentOf(e)
	if n < 0 then
		fail("Exponent must not be negative")
	end
	if n == 0 then
		return wrap({ 1 }, false)
	end
	if #a == 0 then
		return a
	end
	local neg = a.neg and odd
	if #a == 1 and a[1] == 1 then
		return wrap({ 1 }, neg)
	end
	-- log10 of |a|, from its top limbs, bounds the result's size before any work; the
	-- margin of one digit leaves the exact check to the end
	local na = #a
	local top = a[na] + (if na > 1 then a[na - 1] / BASE else 0)
	local lg = math.log10(top) + (na - 1) * LOG_BASE
	if n * lg > max + 1 then
		tooBig(max)
	end
	local result = { 1 }
	local base = copyMag(a)
	while true do
		if n % 2 == 1 then
			result = checkMag(mulMag(result, base), max)
		end
		n = floor(n / 2)
		if n == 0 then
			break
		end
		base = checkMag(mulMag(base, base), max)
	end
	return wrap(result, neg)
end

local function checkPowmod(x, what: string, max: number)
	if digitsOfMag(x) > max then
		fail(sfmt("powmod takes %s of at most %s digits", what, Big.groupDigits(max)))
	end
end

-- (a ^ e) mod m, for e >= 0 and m not zero. The result has m's sign, as with mod.
function Big.powmod(a: any, e: any, m: any, limits: any?): any
	a, e, m = new(a, limits), new(e, limits), new(m, limits)
	local max = Big.powmodLimit(limits)
	if #m == 0 then
		fail("Modulus must not be zero")
	end
	if e.neg then
		fail("Exponent must not be negative")
	end
	checkPowmod(m, "a modulus", max)
	checkPowmod(e, "an exponent", max)
	local mm = copyMag(m)
	if #mm == 1 and mm[1] == 1 then
		return wrap({}, false)
	end
	-- the base reduced into [0, |m|)
	local _, base = divMag(a, mm)
	if a.neg and #base > 0 then
		base = subMag(mm, base)
	end
	local result = { 1 }
	if #e > 0 then
		-- the exponent's bits, most significant first
		local bits = Big.tostring(e, 2)
		for i = 1, #bits do
			check()
			local _, r = divMag(mulMag(result, result), mm)
			result = r
			if sbyte(bits, i) == 49 then
				_, r = divMag(mulMag(result, base), mm)
				result = r
			end
		end
	end
	local r = wrap(result, false)
	if m.neg and #result > 0 then
		r = addSigned(r, false, m, true, math.huge)
	end
	return r
end

-- The floor of the square root of a >= 0.
function Big.sqrt(a: any): any
	a = new(a)
	if a.neg then
		fail("Square root of a negative number")
	end
	local n = #a
	if n == 0 then
		return a
	end
	if n <= 2 then
		local v = a[1] + (if n == 2 then a[2] * BASE else 0)
		local r = floor(math.sqrt(v))
		while r * r > v do
			r -= 1
		end
		while (r + 1) * (r + 1) <= v do
			r += 1
		end
		return fromNumber(r)
	end
	-- a start from the top two or three limbs, then Newton steps down to the root
	local shift = n - 2
	if shift % 2 == 1 then
		shift -= 1
	end
	local top = 0
	for i = n, shift + 1, -1 do
		top = top * BASE + a[i]
	end
	-- est is at least sqrt(top + 1), so x starts at or above the root
	local est = fromNumber(floor(math.sqrt(top) * (1 + 1e-12) + 2))
	local half = shift / 2
	local x = tcreate(half + #est, 0)
	for i = 1, #est do
		x[half + i] = est[i]
	end
	while true do
		local q = divMag(a, x)
		local y = divSmall(addMag(x, q), 2)
		if cmpMag(y, x) >= 0 then
			break
		end
		x = y
	end
	return wrap(x, false)
end

-- The greatest common divisor of |a| and |b| (0 when both are 0).
function Big.gcd(a: any, b: any): any
	a, b = new(a), new(b)
	local x, y = copyMag(a), copyMag(b)
	while #y > 0 do
		if #y <= 2 and #x <= 2 then
			local p = (x[1] or 0) + (if #x == 2 then x[2] * BASE else 0)
			local q = y[1] + (if #y == 2 then y[2] * BASE else 0)
			while q ~= 0 do
				p, q = q, p % q
			end
			return fromNumber(p)
		end
		local _, r = divMag(x, y)
		x, y = y, r
		check()
	end
	return wrap(x, false)
end

---------------------------------------------------------------------------------------------
-- text

-- Writes a in base 2 to 36 (lowercase letters), with a leading "-" when it is negative.
function Big.tostring(a: any, base: number?): string
	a = new(a)
	local b = checkBase(base)
	local n = #a
	if n == 0 then
		return "0"
	end
	if b == 10 then
		local parts = tcreate(n + 1)
		if a.neg then
			table.insert(parts, "-")
		end
		table.insert(parts, sfmt("%d", a[n]))
		for i = n - 1, 1, -1 do
			table.insert(parts, sfmt("%07d", a[i]))
		end
		return table.concat(parts)
	end
	local chunk = CHUNK[b]
	local p, k = chunk[1], chunk[2]
	local m = copyMag(a)
	local pieces = {}
	while #m > 0 do
		check()
		local r
		m, r = divSmall(m, p)
		local s = tcreate(k)
		for i = k, 1, -1 do
			local d = r % b
			s[i] = ssub(DIGITS, d + 1, d + 1)
			r = (r - d) / b
		end
		table.insert(pieces, table.concat(s))
	end
	local out = tcreate(#pieces + 1)
	if a.neg then
		table.insert(out, "-")
	end
	table.insert(out, (string.match(pieces[#pieces], "^0*(.+)$")))
	for i = #pieces - 1, 1, -1 do
		table.insert(out, pieces[i])
	end
	return table.concat(out)
end

-- The nearest double (an infinity past the largest double).
function Big.tonumber(a: any): number
	a = new(a)
	local n = #a
	if n <= 2 then
		local v = (a[1] or 0) + (if n == 2 then a[2] * BASE else 0)
		return if a.neg then -v else v
	end
	if digitsOfMag(a) > 310 then
		return if a.neg then -math.huge else math.huge
	end
	return tonumber(Big.tostring(a)) :: number
end

-- Formats a with Format.format (see format.luau): Big.format(x, "suffix") is "1.23Qa".
function Big.format(a: any, style: any, digits: number?, trim: boolean?, limits: any?): string
	return require("./format").format(new(a, limits), style, digits, trim, limits)
end

-- Reads text in any notation as an exact Big ("1.5K" is 1500), with Format.parseBig.
function Big.parseFormatted(text: string, limits: any?): any
	return require("./format").parseBig(text, limits)
end

---------------------------------------------------------------------------------------------
-- operators

local function noDivide()
	fail("Big has no / operator: use // (rounds down) or Big.quot (rounds toward zero)")
end

MT.__add = Big.add
MT.__sub = Big.sub
MT.__mul = Big.mul
MT.__idiv = Big.div
MT.__div = noDivide
MT.__mod = Big.mod
MT.__pow = Big.pow
MT.__unm = Big.neg
MT.__eq = function(a, b)
	return Big.compare(a, b) == 0
end
MT.__lt = function(a, b)
	return Big.compare(a, b) < 0
end
MT.__le = function(a, b)
	return Big.compare(a, b) <= 0
end
MT.__tostring = function(a)
	return Big.tostring(a)
end
MT.__concat = function(a, b)
	return (if type(a) == "string" then a else Big.tostring(a))
		.. (if type(b) == "string" then b else Big.tostring(b))
end

ONE = wrap({ 1 }, false)
Big.ZERO = wrap({}, false)
Big.ONE = ONE

-- for tests and the bench: the two multipliers on their own, and the limbs
function Big._mulSchool(a: any, b: any): any
	a, b = new(a), new(b)
	return wrap(mulSchool(a, b), a.neg ~= b.neg)
end

function Big._mulKaratsuba(a: any, b: any, limit: number?): any
	a, b = new(a), new(b)
	return wrap(mulKaratsuba(a, b, limit or 2), a.neg ~= b.neg)
end

function Big._limbs(a: any): { number }
	return copyMag(new(a))
end

return Big
