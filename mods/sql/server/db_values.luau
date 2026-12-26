--!nonstrict
-- Values, conversion into a column's type, encoding rows and headers, and statement
-- clocks: one statement's time and work budgets, which charge counts against.

-- tells database.luau that this part has loaded again
require("./db_stamp").loaded = os.clock()

local Helpers = require("@lib_helpers/server/api")

local M = {}

function M.make(P)
	local NULL, fail, defaults, run = P.NULL, P.fail, P.defaults, P.run

	------------------------------------------------------------------------------
	-- Statement clocks

	local function overTime(ck)
		fail("query too large: it ran longer than %s ms", string.format("%g", ck.ms))
	end

	-- The time and step budgets of one statement; maxTime is in milliseconds, nil for none.
	local function newClock(maxTime: number?, maxLike: number?)
		return {
			n = 0,
			work = 0,
			ms = maxTime or 0,
			deadline = if maxTime then os.clock() + maxTime / 1000 else math.huge,
			likeSteps = 0,
			maxLike = maxLike or defaults.maxLikeSteps,
		}
	end

	-- Counts one unit of work; every 256 units, checks the deadline.
	local function tick(ck)
		local n = ck.n + 1
		ck.n = n
		if n % 256 == 0 and os.clock() > ck.deadline then
			overTime(ck)
		end
	end

	-- Counts w units of work at once, such as one for each term of an ORDER BY a comparison
	-- reads; checks the deadline each time the count passes a multiple of 256.
	local function tickN(ck, w: number)
		local n = ck.n + w
		ck.n = n
		if n % 256 < w and os.clock() > ck.deadline then
			overTime(ck)
		end
	end

	-- Counts the work of a function call, ||, or a LIKE match of the running statement: one
	-- unit, plus one for each KB of text it reads. Every 16 units, checks the deadline, so
	-- expressions that are slow per row stop in time even in a table of a few rows.
	local function charge(bytes: number)
		local ck = run.clock
		if not ck then
			return
		end
		local w = ck.work + 1 + bytes // 1024
		if w >= 16 then
			w = 0
			if os.clock() > ck.deadline then
				overTime(ck)
			end
		end
		ck.work = w
	end

	------------------------------------------------------------------------------
	-- Values

	local INT, REAL, TEXT, BOOL, VEC, COLOR =
		"INTEGER", "REAL", "TEXT", "BOOLEAN", "VECTOR", "COLOR"

	local TYPE_NAMES = {
		INTEGER = INT,
		INT = INT,
		REAL = REAL,
		FLOAT = REAL,
		DOUBLE = REAL,
		TEXT = TEXT,
		BOOLEAN = BOOL,
		BOOL = BOOL,
		VECTOR = VEC,
		COLOR = COLOR,
	}

	local function isInt(v)
		return typeof(v) == "integer"
	end

	-- The SQL kind of a value: "null", "integer", "real", "text", "boolean", "vector", "color".
	local function kindOf(v): string
		if v == NULL or v == nil then
			return "null"
		end
		local t = typeof(v)
		if t == "integer" then
			return "integer"
		elseif t == "number" then
			return "real"
		elseif t == "string" then
			return "text"
		elseif t == "boolean" then
			return "boolean"
		elseif t == "Vector3" then
			return "vector"
		elseif t == "Color" then
			return "color"
		end
		return t
	end

	local I0, I1, I4 = integer.create(0), integer.create(1), integer.create(4)
	local I64, I64N = integer.create(64), integer.create(-64)
	local INT_MAX = integer.fromstring("9223372036854775807")
	local INT_MIN = integer.fromstring("-9223372036854775808")

	-- integer.fromstring saturates text out of range; this returns nil for it instead.
	local function intFromText(t: string)
		local v = integer.fromstring(t)
		if v ~= nil and (v == INT_MAX or v == INT_MIN) then
			local sign, digits = string.match(t, "^%s*([+-]?)0*(%d+)%s*$")
			local edge = if v == INT_MAX then "9223372036854775807" else "9223372036854775808"
			if digits ~= edge or (v == INT_MIN) ~= (sign == "-") then
				return nil
			end
		end
		return v
	end

	local function toInt(n: number)
		return integer.create(n)
	end

	-- SQLite prints a REAL with "%!.15g": always a decimal point or exponent.
	local function realText(r: number): string
		if r ~= r then
			return ""
		elseif r == math.huge then
			return "Inf"
		elseif r == -math.huge then
			return "-Inf"
		elseif r == 0 then
			return "0.0" -- -0.0 too, as SQLite prints it
		end
		local s = string.format("%.15g", r)
		if string.find(s, "e", 1, true) then
			local m, e = string.match(s, "^([^e]+)e(.*)$")
			if not string.find(m, ".", 1, true) then
				m ..= ".0"
			end
			s = m .. "e" .. e
		elseif not string.find(s, ".", 1, true) then
			s ..= ".0"
		end
		return s
	end

	local function g17(r: number): string
		return string.format("%.17g", r)
	end

	local function textOf(v): string?
		if v == NULL then
			return nil
		end
		local t = typeof(v)
		if t == "string" then
			return v
		elseif t == "integer" then
			return tostring(v)
		elseif t == "number" then
			return realText(v)
		elseif t == "boolean" then
			return if v then "1" else "0"
		elseif t == "Vector3" then
			return string.format("%s,%s,%s", g17(v.x), g17(v.y), g17(v.z))
		elseif t == "Color" then
			return string.format("%s,%s,%s,%s", g17(v.r), g17(v.g), g17(v.b), g17(v.a))
		end
		return tostring(v)
	end

	-- Leading numeric prefix of text, as SQLite reads text in arithmetic: integer when it has no
	-- point or exponent and fits, else real; 0 when there is no number.
	-- Reads the parts in one pass: sign, digits, point and digits, then an exponent only when
	-- digits follow its e, so "1e" and "1e+" read as 1.
	local function numericPrefix(s: string)
		local _, e = string.find(s, "^%s*[+-]?")
		local start = (string.find(s, "%S") or 1) :: number
		local _, intEnd = string.find(s, "^%d*", (e :: number) + 1)
		local last = intEnd :: number
		local digits = last - (e :: number)
		local isReal = false
		if string.byte(s, last + 1) == 46 then -- "."
			local _, fracEnd = string.find(s, "^%d*", last + 2)
			digits += (fracEnd :: number) - (last + 1)
			if digits > 0 then
				isReal = true
				last = fracEnd :: number
			end
		end
		if digits == 0 then
			return I0
		end
		local _, expEnd = string.find(s, "^[eE][+-]?%d+", last + 1)
		if expEnd then
			isReal = true
			last = expEnd
		end
		local body = string.sub(s, start, last)
		if not isReal then
			local i = intFromText((string.gsub(body, "^%+", "")))
			if i then
				return i
			end
		end
		return tonumber(body) or I0
	end

	-- s without the spaces (as %s matches them) at either end, in time linear in #s.
	local trimSpace = Helpers.trim

	-- The parts of a number, each read as far as it goes, with no backtracking between them.
	local NUMBER_PARTS = { "^[+-]?", "^%d*", "^%.?", "^%d*", "^[eE]?", "^[+-]?", "^%d*" }

	-- Whether all of t has the shape [+-]?%d*%.?%d*[eE]?[+-]?%d*, in time linear in #t.
	local function numberShaped(t: string): boolean
		local p = 1
		for _, part in NUMBER_PARTS do
			local _, e = string.find(t, part, p)
			p = (e :: number) + 1
		end
		return p > #t
	end

	-- Whether all of s is one number (spaces around allowed), and that number.
	local function wholeNumber(s: string)
		local t = trimSpace(s)
		if t == "" then
			return nil
		end
		if string.match(t, "^[+-]?%d+$") then
			local i = intFromText((string.gsub(t, "^%+", "")))
			if i then
				return i
			end
			return tonumber(t)
		end
		if numberShaped(t) and string.find(t, "%d") then
			return tonumber(t)
		end
		return nil
	end

	-- A value as a number for arithmetic: integer, real or NULL.
	local function numeric(v)
		local t = typeof(v)
		if t == "integer" or t == "number" then
			return v
		elseif v == NULL then
			return NULL
		elseif t == "boolean" then
			return if v then I1 else I0
		elseif t == "string" then
			charge(#v)
			return numericPrefix(v)
		end
		fail("can't use a %s value as a number", string.upper(kindOf(v)))
	end

	local function asReal(v): number
		if isInt(v) then
			return integer.tonumber(v)
		end
		return v
	end

	-- Truthiness: NULL is false, numbers are true when not 0.
	local function truthy(v): boolean
		if v == NULL then
			return false
		end
		local t = typeof(v)
		if t == "boolean" then
			return v
		elseif t == "integer" then
			return v ~= I0
		elseif t == "number" then
			return v ~= 0
		elseif t == "string" then
			charge(#v)
			local n = numericPrefix(v)
			return if isInt(n) then n ~= I0 else n ~= 0
		end
		return true
	end

	local TYPE_RANK =
		{ null = 0, integer = 1, real = 1, boolean = 1, text = 2, vector = 3, color = 4 }

	local function vecKey(v)
		return textOf(v)
	end

	-- An INTEGER against a REAL, exactly, as SQLite does: 9223372036854775807 is less than
	-- 9223372036854775808.0, though both are the same as doubles.
	local function intRealCompare(i, r: number): number
		if r ~= r then
			return 1
		elseif r < -9.2233720368547758e18 then
			return 1
		elseif r >= 9.2233720368547758e18 then
			return -1
		end
		local y = toInt(if r < 0 then math.ceil(r) else math.floor(r))
		if i < y then
			return -1
		elseif i > y then
			return 1
		end
		local x = integer.tonumber(i)
		return if x < r then -1 elseif x > r then 1 else 0
	end

	-- SQLite ordering: NULL < numbers < text < others. Returns -1, 0 or 1.
	local function compare(a, b): number
		-- two texts, two integers, or two reals that aren't NaN
		local ta = typeof(a)
		if ta == typeof(b) and (ta == "string" or ta == "integer" or ta == "number") then
			if a < b then
				return -1
			elseif a > b then
				return 1
			elseif a == b then
				return 0
			end
		end
		local ka, kb = kindOf(a), kindOf(b)
		local ra, rb = TYPE_RANK[ka] or 5, TYPE_RANK[kb] or 5
		if ra ~= rb then
			return if ra < rb then -1 else 1
		end
		if ra == 1 then
			if ka == "boolean" then
				a = if a then I1 else I0
				ka = "integer"
			end
			if kb == "boolean" then
				b = if b then I1 else I0
				kb = "integer"
			end
			if ka == "integer" and kb == "integer" then
				return if a < b then -1 elseif a > b then 1 else 0
			elseif ka == "integer" then
				return intRealCompare(a, b)
			elseif kb == "integer" then
				return -intRealCompare(b, a)
			end
			local x, y = asReal(a), asReal(b)
			if x ~= x or y ~= y then
				-- NaN, which the engine never makes, sorts before the other numbers
				return if x == x then 1 elseif y == y then -1 else 0
			end
			return if x < y then -1 elseif x > y then 1 else 0
		elseif ra == 2 then
			return if a < b then -1 elseif a > b then 1 else 0
		elseif ra == 0 then
			return 0
		end
		local x, y = vecKey(a), vecKey(b)
		return if x < y then -1 elseif x > y then 1 else 0
	end

	------------------------------------------------------------------------------
	-- Conversion into a column's type (SQLite STRICT: only lossless conversions)

	local function intFromReal(r: number)
		if
			r ~= r
			or r ~= math.floor(r)
			or r < -9.2233720368547758e18
			or r >= 9.2233720368547758e18
		then
			return nil
		end
		return toInt(r)
	end

	-- A value of SQL type VECTOR or COLOR. As in the REAL columns, there is no -0.
	local makeVector, makeColor = nil, nil
	local function setValueMakers(vec, col)
		makeVector, makeColor = vec, col
	end
	local function newVector(x: number, y: number, z: number)
		return (makeVector or Vector3)(x + 0, y + 0, z + 0)
	end
	local function newColor(r: number, g: number, b: number, a: number)
		return (makeColor or Color)(r + 0, g + 0, b + 0, a + 0)
	end

	-- v as a value of its own: a Vector3 or a Color can be changed in place, so the tables
	-- share none with the code around them.
	local function ownValue(v)
		local t = typeof(v)
		if t == "Vector3" then
			return newVector(v.x, v.y, v.z)
		elseif t == "Color" then
			return newColor(v.r, v.g, v.b, v.a)
		end
		return v
	end

	local function convert(colType: string, v)
		if v == NULL then
			return NULL
		end
		local t = typeof(v)
		if colType == INT then
			if t == "integer" then
				return v
			elseif t == "number" then
				return intFromReal(v)
			elseif t == "boolean" then
				return if v then I1 else I0
			elseif t == "string" then
				charge(#v)
				local n = wholeNumber(v)
				if n == nil then
					return nil
				end
				if isInt(n) then
					return n
				end
				return intFromReal(n)
			end
		elseif colType == REAL then
			if t == "number" then
				-- -0.0 is stored as 0.0, as SQLite does, so equal numbers are one key
				return v + 0
			elseif t == "integer" then
				return integer.tonumber(v)
			elseif t == "string" then
				charge(#v)
				local n = wholeNumber(v)
				return n and asReal(n) + 0
			end
		elseif colType == TEXT then
			if t == "string" then
				return v
			elseif t == "integer" or t == "number" then
				return textOf(v)
			end
		elseif colType == BOOL then
			if t == "boolean" then
				return v
			elseif t == "integer" then
				if v == I0 then
					return false
				elseif v == I1 then
					return true
				end
			elseif t == "number" then
				if v == 0 then
					return false
				elseif v == 1 then
					return true
				end
			elseif t == "string" then
				charge(#v)
				local l = string.lower(v)
				if l == "true" or l == "1" then
					return true
				elseif l == "false" or l == "0" then
					return false
				end
			end
		elseif colType == VEC then
			if t == "Vector3" then
				return v
			end
		elseif colType == COLOR then
			if t == "Color" then
				return v
			end
		end
		return nil
	end

	local KIND_TYPE =
		{ integer = INT, real = REAL, text = TEXT, boolean = BOOL, vector = VEC, color = COLOR }

	local function store(tbl, col, v)
		local out = convert(col.type, v)
		if out == nil then
			fail(
				"cannot store %s value in %s column %s.%s",
				KIND_TYPE[kindOf(v)] or string.upper(kindOf(v)),
				col.type,
				tbl.name,
				col.name
			)
		end
		return out
	end

	-- A parameter or Lua value as a SQL value.
	local function fromLua(v)
		if v == nil then
			return NULL
		end
		local t = typeof(v)
		if t == "number" and v ~= v then
			return NULL
		end
		if t == "integer" or t == "number" or t == "string" or t == "boolean" or v == NULL then
			return v
		elseif t == "Vector3" or t == "Color" then
			return ownValue(v)
		end
		fail("can't use a %s as a SQL value", t)
	end

	------------------------------------------------------------------------------
	-- Encoding rows and headers

	local percentEncode, percentDecode = Helpers.percentEncode, Helpers.percentDecode

	local function esc(s: string): string
		return percentEncode(s, "[%%,%c]")
	end

	local function escWord(s: string): string
		return percentEncode(s, "[%%,%s%c]")
	end

	local function unesc(s: string): string
		return percentDecode(s) :: string
	end

	local function encodeValue(v): string
		if v == NULL then
			return "n"
		end
		local t = typeof(v)
		if t == "integer" then
			return "i" .. tostring(v)
		elseif t == "number" then
			return if v ~= v then "n" else "r" .. g17(v)
		elseif t == "string" then
			return "s" .. esc(v)
		elseif t == "boolean" then
			return if v then "b1" else "b0"
		elseif t == "Vector3" then
			return "v" .. g17(v.x) .. ";" .. g17(v.y) .. ";" .. g17(v.z)
		elseif t == "Color" then
			return "c" .. g17(v.r) .. ";" .. g17(v.g) .. ";" .. g17(v.b) .. ";" .. g17(v.a)
		end
		fail("can't store a %s", t)
	end

	local function decodeValue(s: string)
		local tag = string.byte(s)
		if tag == 115 then -- s
			return unesc(string.sub(s, 2))
		elseif tag == 105 then -- i
			return intFromText(string.sub(s, 2))
		elseif tag == 110 then -- n
			return if #s == 1 then NULL else nil
		elseif tag == 114 then -- r
			local r = tonumber(string.sub(s, 2))
			if r ~= r then
				return NULL
			end
			return r and r + 0
		elseif tag == 98 then -- b
			return if s == "b1" then true elseif s == "b0" then false else nil
		elseif tag == 118 then -- v
			local x, y, z = string.match(s, "^v([^;]+);([^;]+);([^;]+)$")
			x, y, z = tonumber(x), tonumber(y), tonumber(z)
			if not (x and y and z) then
				return nil
			end
			return newVector(x, y, z)
		elseif tag == 99 then -- c
			local r, g, b, a = string.match(s, "^c([^;]+);([^;]+);([^;]+);([^;]+)$")
			r, g, b, a = tonumber(r), tonumber(g), tonumber(b), tonumber(a)
			if not (r and g and b and a) then
				return nil
			end
			return newColor(r, g, b, a)
		end
		return nil
	end

	return {
		asReal = asReal,
		BOOL = BOOL,
		charge = charge,
		compare = compare,
		convert = convert,
		decodeValue = decodeValue,
		encodeValue = encodeValue,
		escWord = escWord,
		fromLua = fromLua,
		I0 = I0,
		I1 = I1,
		I4 = I4,
		I64 = I64,
		I64N = I64N,
		INT = INT,
		INT_MAX = INT_MAX,
		INT_MIN = INT_MIN,
		intFromReal = intFromReal,
		intFromText = intFromText,
		isInt = isInt,
		KIND_TYPE = KIND_TYPE,
		kindOf = kindOf,
		newClock = newClock,
		numeric = numeric,
		overTime = overTime,
		ownValue = ownValue,
		REAL = REAL,
		realText = realText,
		setValueMakers = setValueMakers,
		store = store,
		TEXT = TEXT,
		textOf = textOf,
		tick = tick,
		tickN = tickN,
		toInt = toInt,
		truthy = truthy,
		TYPE_NAMES = TYPE_NAMES,
		unesc = unesc,
		wholeNumber = wholeNumber,
	}
end

return M
