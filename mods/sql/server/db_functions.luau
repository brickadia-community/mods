--!nonstrict
-- Arithmetic, bit operations, UTF-8, LIKE and GLOB, the scalar functions, and REGEXP and
-- the regexp_ functions (through regex, Database.setRegex).

-- tells database.luau that this part has loaded again
require("./db_stamp").loaded = os.clock()

local Helpers = require("@lib_helpers/server/api")

local M = {}

function M.make(P)
	local NULL, fail, failAt, LIMITS, MAX_TEXT = P.NULL, P.fail, P.failAt, P.LIMITS, P.MAX_TEXT
	local V = P.values
	local asReal, charge, compare, I0 = V.asReal, V.charge, V.compare, V.I0
	local I1, I64, I64N, INT_MAX = V.I1, V.I64, V.I64N, V.INT_MAX
	local INT_MIN, isInt, kindOf = V.INT_MIN, V.isInt, V.kindOf
	local numeric, overTime, textOf, toInt = V.numeric, V.overTime, V.textOf, V.toInt
	local truthy, wholeNumber = V.truthy, V.wholeNumber

	------------------------------------------------------------------------------
	-- Expressions: compiled to closures over env, where env[i] is the values of source i
	-- (env[i][0] is its row id) and env.aggv holds a group's aggregate results.

	-- The whole part of a REAL as an INTEGER, at most the largest and at least the smallest one.
	local function integerPart(r: number)
		if r ~= r then
			return I0
		elseif r >= 9.2233720368547758e18 then
			return INT_MAX
		elseif r <= -9.2233720368547758e18 then
			return INT_MIN
		end
		return toInt(if r < 0 then math.ceil(r) else math.floor(r))
	end

	-- A value as SQLite's sqlite3_value_int64 reads it (CAST AS INTEGER, the bit operators, and
	-- the integer arguments of functions): text gives the integer at its start, so '1e2' is 1,
	-- and saturates past the 64-bit range.
	local function toIntValue(v)
		if type(v) == "string" then
			charge(#v)
			local digits = string.match(v, "^%s*([+-]?%d+)")
			if not digits then
				return I0
			end
			return integer.fromstring((string.gsub(digits, "^%+", "")))
		end
		v = numeric(v)
		if v == NULL then
			return NULL
		end
		if isInt(v) then
			return v
		end
		return integerPart(v)
	end

	local function arith(op: string, a, b)
		if a == NULL or b == NULL then
			return NULL
		end
		local left, right = a, b
		a, b = numeric(a), numeric(b)
		if isInt(a) and isInt(b) then
			if op == "+" then
				local r = a + b
				if (a >= I0) == (b >= I0) and (r >= I0) ~= (a >= I0) then
					return integer.tonumber(a) + integer.tonumber(b)
				end
				return r
			elseif op == "-" then
				local r = a - b
				if (a >= I0) ~= (b >= I0) and (r >= I0) ~= (a >= I0) then
					return integer.tonumber(a) - integer.tonumber(b)
				end
				return r
			elseif op == "*" then
				if a == I0 or b == I0 then
					return I0
				end
				-- INT_MIN * -1 overflows, and dividing INT_MIN by -1 to check it would raise
				if (a == -I1 and b == INT_MIN) or (b == -I1 and a == INT_MIN) then
					return integer.tonumber(a) * integer.tonumber(b)
				end
				local r = a * b
				if integer.div(r, b) ~= a then
					return integer.tonumber(a) * integer.tonumber(b)
				end
				return r
			elseif op == "/" then
				if b == I0 then
					return NULL
				end
				if a == INT_MIN and b == -I1 then
					return -integer.tonumber(a)
				end
				return integer.div(a, b)
			else
				if b == I0 then
					return NULL
				end
				if b == -I1 then
					return I0
				end
				return integer.rem(a, b)
			end
		end
		local x, y = asReal(a), asReal(b)
		local r
		if op == "+" then
			r = x + y
		elseif op == "-" then
			r = x - y
		elseif op == "*" then
			r = x * y
		elseif op == "/" then
			if y == 0 then
				return NULL
			end
			r = x / y
		end
		if r then
			-- as SQLite: a result that isn't a number (Inf - Inf, 0 * Inf) is NULL
			return if r ~= r then NULL else r
		end
		-- % works on the integer parts and gives a REAL; of a text it reads only the integer at
		-- its start
		local ix, iy = toIntValue(left), toIntValue(right)
		if iy == I0 then
			return NULL
		end
		if iy == -I1 then
			return 0.0
		end
		return integer.tonumber(integer.rem(ix, iy))
	end

	local function bitop(op: string, a, b)
		if a == NULL or b == NULL then
			return NULL
		end
		a, b = toIntValue(a), toIntValue(b)
		if op == "&" then
			return integer.band(a, b)
		elseif op == "|" then
			return integer.bor(a, b)
		elseif op == "<<" or op == ">>" then
			-- as SQLite: a negative shift goes the other way, and 64 or more shifts everything out
			local left = op == "<<"
			if b < I0 then
				left = not left
				b = if b > I64N then -b else I64
			end
			if b >= I64 then
				return if a >= I0 or left then I0 else -I1
			elseif left then
				return integer.lshift(a, b)
			end
			return integer.arshift(a, b)
		end
		return NULL
	end

	-- Characters are read as SQLite reads them: a byte below 0xC0 is one character, and a byte
	-- from 0xC0 up takes the continuation bytes (0x80 to 0xBF) after it. For valid UTF-8 these
	-- are its characters, and invalid text still splits without an error.
	local function nextChar(s: string, i: number): number
		local c = string.byte(s, i)
		if not c then
			return i + 1
		end
		i += 1
		if c >= 0xC0 then
			local b = string.byte(s, i)
			while b and b >= 0x80 and b < 0xC0 do
				i += 1
				b = string.byte(s, i)
			end
		end
		return i
	end

	local function utf8len(s: string): number
		local n = utf8.len(s)
		if n then
			return n
		end
		local c, i, len = 0, 1, #s
		while i <= len do
			c += 1
			i = nextChar(s, i)
		end
		return c
	end

	-- The code point of the character from i to j - 1, decoded as SQLite does (0xFFFD for an
	-- overlong form, a surrogate or a noncharacter): ported from READ_UTF8 in SQLite's utf.c
	-- (public domain; see docs/README.md, Credits).
	local LEAD_BITS =
		{ [0xC0] = 0x1F, [0xE0] = 0x0F, [0xF0] = 0x07, [0xF8] = 0x03, [0xFC] = 0x01, [0xFE] = 0 }
	local function codeAt(s: string, i: number, j: number): number
		local c = string.byte(s, i) :: number
		if c < 0xC0 then
			return c
		end
		if c < 0xE0 then
			c = bit32.band(c, LEAD_BITS[0xC0])
		elseif c < 0xF0 then
			c = bit32.band(c, LEAD_BITS[0xE0])
		elseif c < 0xF8 then
			c = bit32.band(c, LEAD_BITS[0xF0])
		elseif c < 0xFC then
			c = bit32.band(c, LEAD_BITS[0xF8])
		elseif c < 0xFE then
			c = bit32.band(c, LEAD_BITS[0xFC])
		else
			c = 0
		end
		for k = i + 1, j - 1 do
			c = bit32.lshift(c, 6) + bit32.band(string.byte(s, k) :: number, 0x3F)
			c = bit32.band(c, 0xFFFFFFFF)
		end
		if
			c < 0x80
			or bit32.band(c, 0xFFFFF800) == 0xD800
			or bit32.band(c, 0xFFFFFFFE) == 0xFFFE
		then
			return 0xFFFD
		end
		return c
	end

	-- A pattern whose only wildcard is % (or * for GLOB) as its literal pieces, or nil.
	local function wildcardPieces(p: string, glob: boolean)
		if glob then
			if string.find(p, "[%?%[]") then
				return nil
			end
		elseif string.find(p, "_", 1, true) then
			return nil
		end
		return string.split(p, if glob then "*" else "%")
	end

	-- Matches pieces from wildcardPieces: the first is anchored at the start, the last at the
	-- end, and the ones between are found in order.
	local function piecesMatch(s: string, parts): boolean
		local n = #parts
		if n == 1 then
			return s == parts[1]
		end
		local first, last = parts[1], parts[n]
		if #first + #last > #s then
			return false
		end
		if string.sub(s, 1, #first) ~= first or string.sub(s, #s - #last + 1) ~= last then
			return false
		end
		local pos, stop = #first + 1, #s - #last
		for i = 2, n - 1 do
			local part = parts[i]
			if part ~= "" then
				local a, b = string.find(s, part, pos, true)
				if not a or b > stop then
					return false
				end
				pos = b + 1
			end
		end
		return true
	end

	-- LIKE and GLOB patterns as tokens: ANY_TOKEN (% or *), ONE_TOKEN (_ or ?), a literal
	-- character (lowercased for LIKE, which ignores the case of ASCII letters), or a GLOB set
	-- [...] as { invert, ranges }. Returns nil for a pattern that can never match: one with an
	-- unclosed [ or with the ESCAPE character at its end, as in SQLite.
	local ANY_TOKEN, ONE_TOKEN = {}, {}

	local function likeTokens(p: string, esc: string?, glob: boolean)
		local any = if glob then "*" else "%"
		local one = if glob then "?" else "_"
		-- an ESCAPE character of % or _ stops being a wildcard
		if esc == any then
			any = nil
		elseif esc == one then
			one = nil
		end
		local toks = {}
		local i, m = 1, #p
		local count = 0
		while i <= m do
			count += 1
			if count % 1024 == 0 then
				charge(16384) -- checks the clock
			end
			local j = nextChar(p, i)
			local ch = string.sub(p, i, j - 1)
			if ch == any then
				if toks[#toks] ~= ANY_TOKEN then
					table.insert(toks, ANY_TOKEN)
				end
			elseif ch == one then
				table.insert(toks, ONE_TOKEN)
			elseif esc and ch == esc then
				if j > m then
					return nil
				end
				local k = nextChar(p, j)
				table.insert(toks, string.lower(string.sub(p, j, k - 1)))
				j = k
			elseif glob and ch == "[" then
				-- SQLite's rules: ^ first inverts, ] first is a member, a-z is a range unless the
				-- - is first or last
				local set = { invert = false, ranges = {} }
				local pos = j
				local function read(): (string?, number)
					if pos > m then
						return nil, 0
					end
					local e = nextChar(p, pos)
					local c, code = string.sub(p, pos, e - 1), codeAt(p, pos, e)
					pos = e
					return c, code
				end
				local c2, code = read()
				if c2 == "^" then
					set.invert = true
					c2, code = read()
				end
				if c2 == "]" then
					table.insert(set.ranges, { code, code })
					c2, code = read()
				end
				local prior = nil
				while c2 and c2 ~= "]" do
					local after = string.sub(p, pos, pos)
					if c2 == "-" and after ~= "]" and after ~= "" and prior then
						local _, hi = read()
						table.insert(set.ranges, { prior, hi })
						prior = nil
					else
						table.insert(set.ranges, { code, code })
						prior = code
					end
					c2, code = read()
				end
				if not c2 then
					return nil
				end
				table.insert(toks, set)
				j = pos
			else
				table.insert(toks, if glob then ch else string.lower(ch))
			end
			i = j
		end
		return toks
	end

	local function checkSize(n: number)
		if n > MAX_TEXT then
			fail("string or blob too big: %d bytes, the most is %d", n, MAX_TEXT)
		end
	end

	-- Charges a function call for the text its arguments hold, which may not pass LIMITS.argBytes.
	local function chargeArgs(name: string, bytes: number)
		if bytes > LIMITS.argBytes then
			fail(
				"query too large: the arguments of %s() hold more than %d bytes",
				name,
				LIMITS.argBytes
			)
		end
		charge(bytes)
	end

	local function capText(s: string): string
		checkSize(#s)
		return s
	end

	local function likeDone(ck, steps: number)
		ck.likeSteps += steps
		if ck.likeSteps > ck.maxLike then
			fail("query too large: LIKE and GLOB took more than %d steps", ck.maxLike)
		end
	end

	-- Matches s (lowercased for LIKE) against likeTokens' tokens, backtracking to the last
	-- wildcard. Every step, and every range a GLOB set reads, counts toward the statement's LIKE
	-- and GLOB step budget.
	local function likeRun(s: string, toks, ck): boolean
		local n = #s
		local si, ti = 1, 1
		local starT, starS = nil, 1
		local steps = 0
		while true do
			steps += 1
			if steps >= 1024 then
				likeDone(ck, steps)
				steps = 0
				if os.clock() > ck.deadline then
					overTime(ck)
				end
			end
			local t = toks[ti]
			if t == ANY_TOKEN then
				starT, starS = ti, si
				ti += 1
			else
				local ok = false
				local se
				if t ~= nil and si <= n then
					se = nextChar(s, si)
					if t == ONE_TOKEN then
						ok = true
					elseif type(t) == "string" then
						ok = se - si == #t and string.sub(s, si, se - 1) == t
					else
						-- a set costs a step for each range it reads
						local c = codeAt(s, si, se)
						local seen = false
						steps += #t.ranges
						for _, r in t.ranges do
							if c >= r[1] and c <= r[2] then
								seen = true
								break
							end
						end
						ok = seen ~= t.invert
					end
				end
				if ok then
					si, ti = se, ti + 1
				elseif t == nil and si > n then
					likeDone(ck, steps)
					return true
				elseif starT and starS <= n then
					starS = nextChar(s, starS)
					si, ti = starS, starT + 1
				else
					likeDone(ck, steps)
					return false
				end
			end
		end
	end

	-- The byte just past `count` characters of s starting at byte i, counting characters as
	-- nextChar does. valid: whether s is valid UTF-8, where utf8.offset counts the same way.
	local function skipChars(s: string, i: number, count: number, valid: boolean): number
		if count <= 0 then
			return i
		end
		if valid then
			return utf8.offset(s, count + 1, i) or #s + 1
		end
		local n = #s
		while count > 0 and i <= n do
			i = nextChar(s, i)
			count -= 1
		end
		return i
	end

	local function substr(s: string, p1v, p2v)
		-- SQLite's substr on characters
		local ascii = not string.find(s, "[\128-\255]")
		local valid = ascii or utf8.len(s) ~= nil
		local len = if ascii then #s else utf8len(s)
		local p1 = integer.tonumber(p1v)
		local p2
		local negP2 = false
		if p2v ~= nil then
			p2 = integer.tonumber(p2v)
			if p2 < 0 then
				p2 = -p2
				negP2 = true
			end
		else
			p2 = math.huge
		end
		if p1 < 0 then
			p1 += len
			if p1 < 0 then
				p2 += p1
				if p2 < 0 then
					p2 = 0
				end
				p1 = 0
			end
		elseif p1 > 0 then
			p1 -= 1
		elseif p2 > 0 then
			p2 -= 1
		end
		if negP2 then
			p1 -= p2
			if p1 < 0 then
				p2 += p1
				p1 = 0
			end
		end
		-- characters p1 + 1 to last
		local last = math.min(len, p1 + p2)
		if last <= p1 then
			return ""
		end
		if ascii then
			return string.sub(s, p1 + 1, last)
		end
		local i = skipChars(s, 1, p1, valid)
		local j = skipChars(s, i, last - p1, valid)
		return string.sub(s, i, j - 1)
	end

	-- trim, ltrim and rtrim: s without the characters of chars at its start, its end or both.
	local function trimText(s: string, chars: string, left: boolean, right: boolean): string
		local n = #s
		if not string.find(chars, "[\128-\255]") then
			-- ASCII characters: a byte below 0x80 is always a whole character, so both ends
			-- are read a byte at a time
			local set = {}
			for k = 1, #chars do
				set[string.byte(chars, k)] = true
			end
			local a, b = 1, n
			if left then
				while a <= b and set[string.byte(s, a)] do
					a += 1
				end
			end
			if right then
				while b >= a and set[string.byte(s, b)] do
					b -= 1
				end
			end
			return string.sub(s, a, b)
		end
		local set = {}
		local i, m = 1, #chars
		while i <= m do
			local j = nextChar(chars, i)
			set[string.sub(chars, i, j - 1)] = true
			i = j
		end
		local a = 1
		if left then
			while a <= n do
				local j = nextChar(s, a)
				if not set[string.sub(s, a, j - 1)] then
					break
				end
				a = j
			end
		end
		if not right then
			return string.sub(s, a)
		end
		-- one pass forward, keeping the end of the last character not in chars
		local b = a - 1
		i = a
		while i <= n do
			local j = nextChar(s, i)
			if not set[string.sub(s, i, j - 1)] then
				b = j - 1
			end
			i = j
		end
		return string.sub(s, a, b)
	end

	-- round(): ported from roundFunc in SQLite's func.c (public domain; see docs/README.md,
	-- Credits).
	local function sqlRound(x: number, n: number): number
		if n <= 0 then
			if x >= 0 and x < 9.2233720368547758e18 then
				return math.floor(x + 0.5)
			elseif x < 0 and -x < 9.2233720368547758e18 then
				return -math.floor(-x + 0.5)
			end
			return x
		end
		if n > 30 then
			n = 30
		end
		return tonumber(string.format("%." .. n .. "f", x)) :: number
	end

	local FUNCS = {}
	local function arity(name: string, lo: number, hi: number?)
		return function(n: number, at: number?)
			if n < lo or (hi and n > hi) then
				failAt(at, "wrong number of arguments to function %s()", name)
			end
		end
	end
	local FUNC_ARITY = {}
	-- The functions that can return another value for the same arguments: a correlated
	-- subquery that calls one is never answered from the result of an earlier run, and a
	-- subquery in FROM that calls one runs again with each run of the query around it. It
	-- names SQLite's functions of that kind, and those of lib_id, before they are defined, so
	-- that none can be added without it. A value can also be a function of the call's node
	-- that tells whether that call is: db_dates adds one for each date and time function,
	-- true for a call that reads the clock.
	local VOLATILE = {
		changes = true,
		last_insert_rowid = true,
		random = true,
		randomblob = true,
		total_changes = true,
		ulid = true,
		uuid = true,
		uuid7 = true,
	}

	-- The functions that need another mod, each with the check that fails, naming the mod,
	-- when it isn't loaded: added where they are defined.
	local NEEDS = {}

	-- The functions that give one value throughout a statement for the same arguments, so
	-- that a call whose arguments are all constants runs once per statement: added where
	-- they are defined.
	local STABLE = {}

	local function defFunc(name: string, lo: number, hi: number?, f)
		FUNCS[name] = f
		FUNC_ARITY[name] = arity(name, lo, hi)
	end

	local function textArg(v): string
		return textOf(v) :: string
	end

	defFunc("abs", 1, 1, function(a)
		local v = a[1]
		if v == NULL then
			return NULL
		end
		-- text is read as a REAL, as in SQLite
		v = if type(v) == "string" then asReal(numeric(v)) else numeric(v)
		if isInt(v) then
			if v == INT_MIN then
				fail("integer overflow")
			end
			return if v < I0 then -v else v
		end
		return math.abs(v)
	end)
	defFunc("round", 1, 2, function(a)
		local v = a[1]
		if v == NULL or (a[2] ~= nil and a[2] == NULL) then
			return NULL
		end
		local n = if a[2] ~= nil then toIntValue(a[2]) else I0
		return sqlRound(asReal(numeric(v)), integer.tonumber(n))
	end)

	-- The math functions, with the rules of SQLite's func.c (public domain; see docs/README.md,
	-- Credits): an argument counts only when it is a number, or text that is wholly one, as
	-- sqlite3_value_numeric_type reads it, else the result is NULL. ceil, floor, and trunc
	-- give an INTEGER back as it is; the rest give a REAL, and NULL for NaN.
	local function mathArg(v)
		if v == NULL then
			return nil
		elseif type(v) == "string" then
			charge(#v)
			return wholeNumber(v)
		end
		return numeric(v)
	end

	local function realResult(r: number)
		return if r ~= r then NULL else r
	end

	local function trunc(x: number): number
		return if x < 0 then math.ceil(x) else math.floor(x)
	end

	-- ln(1 + x), exact for small x, where Luau has no log1p
	local function log1p(x: number): number
		local u = 1 + x
		if u == 1 then
			return x
		elseif u == math.huge then
			return u
		end
		return math.log(u) * x / (u - 1)
	end

	local LN2 = math.log(2)
	local BIG = 2 ^ 28

	-- The inverse hyperbolic functions, with the formulas of fdlibm's s_asinh.c, e_acosh.c,
	-- and e_atanh.c (https://www.netlib.org/fdlibm/; see docs/README.md, Credits, and
	-- LICENSES/fdlibm.txt): exact near 0 and 1, and with no overflow for large x. fdlibm's
	-- notice:
	--
	--   Copyright (C) 1993 by Sun Microsystems, Inc. All rights reserved.
	--
	--   Developed at SunPro, a Sun Microsystems, Inc. business.
	--   Permission to use, copy, modify, and distribute this
	--   software is freely granted, provided that this notice
	--   is preserved.
	local function asinh(x: number): number
		local a = math.abs(x)
		local r
		if a > BIG then
			r = math.log(a) + LN2
		elseif a > 2 then
			r = math.log(2 * a + 1 / (math.sqrt(a * a + 1) + a))
		else
			r = log1p(a + a * a / (1 + math.sqrt(1 + a * a)))
		end
		return if x < 0 then -r else r
	end

	local function acosh(x: number): number
		if x < 1 then
			return 0 / 0
		elseif x > BIG then
			return math.log(x) + LN2
		elseif x > 2 then
			return math.log(2 * x - 1 / (x + math.sqrt(x * x - 1)))
		end
		local t = x - 1
		return log1p(t + math.sqrt(2 * t + t * t))
	end

	local function atanh(x: number): number
		local a = math.abs(x)
		local r
		if a > 1 then
			return 0 / 0
		elseif a == 1 then
			r = math.huge
		elseif a < 0.5 then
			local t = a + a
			r = 0.5 * log1p(t + t * a / (1 - a))
		else
			r = 0.5 * log1p((a + a) / (1 - a))
		end
		return if x < 0 then -r else r
	end

	for name, f in { ceil = math.ceil, ceiling = math.ceil, floor = math.floor, trunc = trunc } do
		defFunc(name, 1, 1, function(a)
			local v = mathArg(a[1])
			if v == nil then
				return NULL
			elseif isInt(v) then
				return v
			end
			return f(v)
		end)
	end
	for name, f in
		{
			exp = math.exp,
			sqrt = math.sqrt,
			acos = math.acos,
			asin = math.asin,
			atan = math.atan,
			cos = math.cos,
			sin = math.sin,
			tan = math.tan,
			acosh = acosh,
			asinh = asinh,
			atanh = atanh,
			cosh = math.cosh,
			sinh = math.sinh,
			tanh = math.tanh,
			radians = function(x: number): number
				return x * (math.pi / 180)
			end,
			degrees = function(x: number): number
				return x * (180 / math.pi)
			end,
		}
	do
		defFunc(name, 1, 1, function(a)
			local v = mathArg(a[1])
			if v == nil then
				return NULL
			end
			return realResult(f(asReal(v)))
		end)
	end
	-- ln, log10, log2, and log(x), which is log10: NULL for x <= 0
	for name, f in
		{
			ln = math.log,
			log10 = math.log10,
			log2 = function(x: number): number
				return math.log(x, 2)
			end,
		}
	do
		defFunc(name, 1, 1, function(a)
			local v = mathArg(a[1])
			if v == nil then
				return NULL
			end
			local x = asReal(v)
			if x <= 0 then
				return NULL
			end
			return realResult(f(x))
		end)
	end
	-- log(x) and log(base, x). As SQLite reads them, only the base must be a number: x is
	-- read as a REAL whatever it is, its numeric start for text, and 0 for NULL
	defFunc("log", 1, 2, function(a, n)
		local v = mathArg(a[1])
		if v == nil then
			return NULL
		end
		local x = asReal(v)
		if x <= 0 then
			return NULL
		end
		if n == 1 then
			return realResult(math.log10(x))
		end
		local b = math.log(x)
		if b <= 0 then
			return NULL
		end
		local w = a[2]
		x = if w == NULL then 0 else asReal(numeric(w))
		if x <= 0 then
			return NULL
		end
		return realResult(math.log(x) / b)
	end)
	for name, f in
		{
			pow = function(x: number, y: number): number
				return x ^ y
			end,
			power = function(x: number, y: number): number
				return x ^ y
			end,
			atan2 = math.atan2,
			mod = math.fmod,
		}
	do
		defFunc(name, 2, 2, function(a)
			local x, y = mathArg(a[1]), nil
			if x ~= nil then
				y = mathArg(a[2])
			end
			if y == nil then
				return NULL
			end
			return realResult(f(asReal(x), asReal(y)))
		end)
	end
	defFunc("pi", 0, 0, function()
		return math.pi
	end)

	defFunc("lower", 1, 1, function(a)
		if a[1] == NULL then
			return NULL
		end
		return string.lower(textArg(a[1]))
	end)
	defFunc("upper", 1, 1, function(a)
		if a[1] == NULL then
			return NULL
		end
		return string.upper(textArg(a[1]))
	end)
	-- length(): the characters before the first NUL, as in SQLite
	defFunc("length", 1, 1, function(a)
		local v = a[1]
		if v == NULL then
			return NULL
		end
		local s = textArg(v)
		local z = string.find(s, "\0", 1, true)
		if z then
			s = string.sub(s, 1, z - 1)
		end
		return toInt(utf8len(s))
	end)
	local function substrFn(a)
		if a[1] == NULL or a[2] == NULL or (a[3] ~= nil and a[3] == NULL) then
			return NULL
		end
		return substr(
			textArg(a[1]),
			toIntValue(a[2]),
			if a[3] ~= nil then toIntValue(a[3]) else nil
		)
	end
	defFunc("substr", 2, 3, substrFn)
	defFunc("substring", 2, 3, substrFn)
	for _, spec in { { "trim", true, true }, { "ltrim", true, false }, { "rtrim", false, true } } do
		defFunc(spec[1], 1, 2, function(a)
			if a[1] == NULL or (a[2] ~= nil and a[2] == NULL) then
				return NULL
			end
			return trimText(
				textArg(a[1]),
				if a[2] ~= nil then textArg(a[2]) else " ",
				spec[2],
				spec[3]
			)
		end)
	end
	defFunc("replace", 3, 3, function(a)
		if a[1] == NULL or a[2] == NULL then
			return NULL
		end
		local from = textArg(a[2])
		if from == "" then
			return a[1]
		elseif a[3] == NULL then
			return NULL
		end
		local s, to = textArg(a[1]), textArg(a[3])
		-- a plain find (memchr and memcmp in C), with the size checked before each piece goes in
		-- and every match charged
		local out, i, size = {}, 1, #s
		while true do
			local j = string.find(s, from, i, true)
			if not j then
				table.insert(out, string.sub(s, i))
				break
			end
			size += #to - #from
			checkSize(size)
			charge(0)
			table.insert(out, string.sub(s, i, j - 1))
			table.insert(out, to)
			i = j + #from
		end
		return table.concat(out)
	end)
	-- Regular expressions, with JavaScript semantics, through regex (Database.setRegex).
	-- Without it REGEXP and the regexp_ functions fail at compile time. All the regex work of one
	-- statement shares one step budget; see DB:run in database.luau.
	local Regex = nil -- regex's API, from Database.setRegex
	local regexCache = Helpers.cache({ count = 256 })
	-- the last pattern and flags asked for, and their regex
	local lastPattern, lastFlags, lastRe = nil, nil, nil

	local function setRegex(api)
		Regex = api
		regexCache:clear()
		lastPattern, lastFlags, lastRe = nil, nil, nil
	end

	local REGEX_FUNCS = { regexp_like = true, regexp_substr = true, regexp_replace = true }

	local function needRegex(name: string, at: number?)
		if not Regex then
			failAt(at, "%s needs the regex mod", name)
		end
	end
	for name in REGEX_FUNCS do
		NEEDS[name] = needRegex
	end

	local function regexFail(e)
		if Regex.isError(e) then
			if e.kind == "Budget" then
				fail("query too large: %s", e.message)
			elseif e.kind == "SyntaxError" then
				fail("%s", e.message)
			end
			fail("regular expression error: %s", e.message)
		end
		error(e, 0)
	end

	local function regexOf(pattern: string, flags: string)
		if pattern == lastPattern and flags == lastFlags then
			lastRe.lastIndex = 0
			return lastRe
		end
		local key = flags .. "/" .. pattern
		local re = regexCache:get(key)
		if not re then
			local ok, r = pcall(Regex.new, pattern, flags)
			if not ok then
				regexFail(r)
			end
			re = r
			regexCache:set(key, re, 0)
		end
		lastPattern, lastFlags, lastRe = pattern, flags, re
		re.lastIndex = 0
		return re
	end

	local function regexCall(fn, ...)
		local ok, a = pcall(fn, ...)
		if not ok then
			regexFail(a)
		end
		return a
	end

	local function regexTest(s: string, pattern: string, flags: string): boolean
		local re = regexOf(pattern, flags)
		return regexCall(re.test, re, s)
	end

	local function anyNull(a, n: number): boolean
		for i = 1, n do
			if a[i] == NULL then
				return true
			end
		end
		return false
	end

	defFunc("regexp_like", 2, 3, function(a, n)
		if anyNull(a, n) then
			return NULL
		end
		local m = regexTest(textArg(a[1]), textArg(a[2]), if n >= 3 then textArg(a[3]) else "")
		return if m then I1 else I0
	end)
	defFunc("regexp_substr", 2, 3, function(a, n)
		if anyNull(a, n) then
			return NULL
		end
		local re = regexOf(textArg(a[2]), if n >= 3 then textArg(a[3]) else "")
		local m = regexCall(re.exec, re, textArg(a[1]))
		if m == nil then
			return NULL
		end
		return m[0]
	end)
	defFunc("regexp_replace", 3, 4, function(a, n)
		if anyNull(a, n) then
			return NULL
		end
		local re = regexOf(textArg(a[2]), if n >= 4 then textArg(a[4]) else "")
		return capText((regexCall(Regex.replace, textArg(a[1]), re, textArg(a[3]))))
	end)

	defFunc("instr", 2, 2, function(a)
		if a[1] == NULL or a[2] == NULL then
			return NULL
		end
		local s, sub = textArg(a[1]), textArg(a[2])
		local j = string.find(s, sub, 1, true)
		if not j then
			return I0
		end
		return toInt(utf8len(string.sub(s, 1, j - 1)) + 1)
	end)
	defFunc("coalesce", 2, nil, function(a, n)
		for i = 1, n do
			if a[i] ~= NULL then
				return a[i]
			end
		end
		return NULL
	end)
	defFunc("ifnull", 2, 2, function(a)
		return if a[1] ~= NULL then a[1] else a[2]
	end)
	defFunc("nullif", 2, 2, function(a)
		if a[1] ~= NULL and a[2] ~= NULL and compare(a[1], a[2]) == 0 then
			return NULL
		end
		return a[1]
	end)
	defFunc("iif", 3, 3, function(a)
		return if truthy(a[1]) then a[2] else a[3]
	end)
	defFunc("typeof", 1, 1, function(a)
		return kindOf(a[1])
	end)
	defFunc("min", 2, nil, function(a, n)
		local best = a[1]
		for i = 1, n do
			if a[i] == NULL then
				return NULL
			end
			-- of equal values the last wins, as in SQLite: min(1, 1.0) is 1.0
			if compare(a[i], best) <= 0 then
				best = a[i]
			end
		end
		return best
	end)
	defFunc("max", 2, nil, function(a, n)
		local best = a[1]
		for i = 1, n do
			if a[i] == NULL then
				return NULL
			end
			if compare(a[i], best) > 0 then
				best = a[i]
			end
		end
		return best
	end)

	-- hex(): the bytes of the value's text, two upper-case hex digits each; '' for NULL.
	local HEX = {}
	for i = 0, 255 do
		HEX[string.char(i)] = string.format("%02X", i)
	end
	defFunc("hex", 1, 1, function(a)
		local v = a[1]
		if v == NULL then
			return ""
		end
		local s = textArg(v)
		checkSize(2 * #s)
		return (string.gsub(s, ".", HEX))
	end)

	-- A code point as UTF-8, as SQLite's char() writes it.
	local function utf8Char(c: number): string
		if c < 0x80 then
			return string.char(c)
		elseif c < 0x800 then
			return string.char(0xC0 + c // 64, 0x80 + c % 64)
		elseif c < 0x10000 then
			return string.char(0xE0 + c // 4096, 0x80 + (c // 64) % 64, 0x80 + c % 64)
		end
		return string.char(
			0xF0 + c // 262144,
			0x80 + (c // 4096) % 64,
			0x80 + (c // 64) % 64,
			0x80 + c % 64
		)
	end
	local MAX_CODE = toInt(0x10FFFF)
	local SURROGATES, SURROGATES_END = toInt(0xD800), toInt(0xDFFF)
	-- char(): each argument read as an INTEGER (NULL as 0) is a code point; one below 0, past
	-- U+10FFFF, or a UTF-16 surrogate (U+D800 to U+DFFF), which has no UTF-8 form, is U+FFFD.
	-- SQLite writes a surrogate's three bytes as they would be, which isn't UTF-8, and the
	-- game's text fields don't keep.
	defFunc("char", 0, nil, function(a, n)
		local out = table.create(n)
		for i = 1, n do
			local v = a[i]
			local x = if v == NULL then I0 else toIntValue(v)
			if
				x == nil
				or x == NULL
				or x < I0
				or x > MAX_CODE
				or (x >= SURROGATES and x <= SURROGATES_END)
			then
				out[i] = utf8Char(0xFFFD)
			else
				out[i] = utf8Char(integer.tonumber(x))
			end
		end
		return table.concat(out)
	end)

	-- concat() and concat_ws(): the text of the arguments that aren't NULL or empty, joined,
	-- the second with its first argument between them (NULL when that is NULL), as SQLite's
	-- concatFuncCore joins them.
	local function joinText(a, from: number, n: number, sep: string): string
		local parts, size = {}, 0
		for i = from, n do
			local v = a[i]
			if v ~= NULL then
				local s = textArg(v)
				if s ~= "" then
					size += #s + (if #parts > 0 then #sep else 0)
					checkSize(size)
					table.insert(parts, s)
				end
			end
		end
		return table.concat(parts, sep)
	end
	defFunc("concat", 1, nil, function(a, n)
		return joinText(a, 1, n, "")
	end)
	defFunc("concat_ws", 2, nil, function(a, n)
		if a[1] == NULL then
			return NULL
		end
		return joinText(a, 2, n, textArg(a[1]))
	end)

	-- random(): an INTEGER from -(2^53 - 1) to 2^53 - 1, where SQLite's covers all 64 bits, so
	-- that it converts to a Luau number exactly. It comes from Luau's math.random, so it is no
	-- more fit for secrets than SQLite's.
	defFunc("random", 0, 0, function()
		local v = math.random(0, 0x3FFFFFF) * 0x8000000 + math.random(0, 0x7FFFFFF)
		if math.random(0, 1) == 1 then
			v = -v
		end
		return toInt(v)
	end)

	return {
		arith = arith,
		bitop = bitop,
		capText = capText,
		chargeArgs = chargeArgs,
		checkSize = checkSize,
		defFunc = defFunc,
		FUNC_ARITY = FUNC_ARITY,
		FUNCS = FUNCS,
		likeDone = likeDone,
		likeRun = likeRun,
		likeTokens = likeTokens,
		needRegex = needRegex,
		NEEDS = NEEDS,
		STABLE = STABLE,
		piecesMatch = piecesMatch,
		regexTest = regexTest,
		setRegex = setRegex,
		textArg = textArg,
		toIntValue = toIntValue,
		utf8len = utf8len,
		VOLATILE = VOLATILE,
		wildcardPieces = wildcardPieces,
	}
end

return M
