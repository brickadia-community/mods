--!nonstrict
-- The date and time functions: date, time, datetime, julianday, unixepoch, strftime,
-- timediff, and current_date, current_time, and current_timestamp, with SQLite's modifiers.
-- They need lib_datetime (Database.setDatetime), whose time zone table the localtime and utc
-- modifiers read; without it they fail at compile time.
--
-- The parsing, the calendar math, the modifiers, and the output are ported from SQLite's
-- date.c (public domain; see docs/README.md, Credits), so that results match SQLite's to the
-- millisecond: a time is a Julian day number in milliseconds, dates run from -4713-11-24 to
-- 9999-12-31, and out-of-range days such as 2023-02-31 roll over as SQLite rolls them.
-- localtime and utc take their offsets from lib_datetime for the database's timeZone
-- option (UTC by default), where SQLite asks the C library for the host's zone.

-- tells database.luau that this part has loaded again
require("./db_stamp").loaded = os.clock()

local M = {}

function M.make(P)
	local NULL, fail, failAt, run = P.NULL, P.fail, P.failAt, P.run
	local V = P.values
	local asReal, numeric, toInt = V.asReal, V.numeric, V.toInt
	local F = P.functions
	local checkSize, defFunc, textArg = F.checkSize, F.defFunc, F.textArg

	local byte, sub, lower = string.byte, string.sub, string.lower
	local floor, format = math.floor, string.format

	local Time = nil -- lib_datetime's Time, from Database.setDatetime

	local function setDatetime(api)
		Time = if api then api.Time else nil
	end

	-- the functions that need lib_datetime
	local DATE_FUNCS = {
		date = true,
		time = true,
		datetime = true,
		julianday = true,
		unixepoch = true,
		strftime = true,
		timediff = true,
		current_date = true,
		current_time = true,
		current_timestamp = true,
	}

	local function needDatetime(name: string, at: number?)
		if not Time then
			failAt(at, "%s needs the lib_datetime mod", name)
		end
	end

	-- C's integer division and conversion of a double to an integer: toward zero
	local function trunc(x: number): number
		return if x < 0 then -floor(-x) else floor(x)
	end
	local function cdiv(a: number, b: number): number
		return trunc(a / b)
	end
	local function cmod(a: number, b: number): number
		return a - cdiv(a, b) * b
	end

	-- 1970-01-01 00:00:00 as a Julian day number in milliseconds, and the largest one SQLite
	-- takes (9999-12-31 23:59:59.999)
	local UNIX_JD = 210866760000000
	local MAX_JD = 464269060799999

	local function validJulianDay(iJD: number): boolean
		return iJD >= 0 and iJD <= MAX_JD
	end

	local function isspace(c: number?): boolean
		return c == 32 or (c ~= nil and c >= 9 and c <= 13)
	end
	local function isdigit(c: number?): boolean
		return c ~= nil and c >= 48 and c <= 57
	end

	------------------------------------------------------------------------------
	-- DateTime: SQLite's struct of the same name, as a table

	-- pure: the function's name in a CHECK constraint, where a time value can't read the clock
	-- or a time zone; else nil
	local function newDT(pure: string?)
		return {
			pure = pure,
			iJD = 0,
			Y = 0,
			M = 0,
			D = 0,
			h = 0,
			m = 0,
			s = 0,
			tz = 0,
			validJD = false,
			rawS = false,
			validYMD = false,
			validHMS = false,
			validTZ = false,
			isError = false,
			useSubsec = false,
			tzSet = false,
		}
	end

	local function resetDT(p)
		p.iJD, p.Y, p.M, p.D, p.h, p.m, p.s, p.tz = 0, 0, 0, 0, 0, 0, 0, 0
		p.validJD, p.rawS, p.validYMD, p.validHMS, p.validTZ = false, false, false, false, false
		p.isError, p.useSubsec, p.tzSet = false, false, false
	end

	local function datetimeError(p)
		resetDT(p)
		p.isError = true
	end

	local function clearYMD_HMS_TZ(p)
		p.validYMD, p.validHMS, p.validTZ = false, false, false
	end

	-- Reads fields of digits as SQLite's getDigits does: each spec is { digits, least, most,
	-- the byte that must follow (nil for none) }. Returns how many fields were read and their
	-- values.
	local function getDigits(z: string, i: number, specs)
		local vals = {}
		for k, spec in specs do
			local val = 0
			for j = 0, spec[1] - 1 do
				local c = byte(z, i + j)
				if not isdigit(c) then
					return k - 1, vals
				end
				val = val * 10 + (c :: number) - 48
			end
			i += spec[1]
			if val < spec[2] or val > spec[3] or (spec[4] and byte(z, i) ~= spec[4]) then
				return k - 1, vals
			end
			vals[k] = val
			i += 1
		end
		return #specs, vals
	end

	local DASH, COLON = 45, 58
	local YMD = { { 4, 0, 14712, DASH }, { 2, 1, 12, DASH }, { 2, 1, 31 } }
	local HM = { { 2, 0, 24, COLON }, { 2, 0, 59 } }
	local SS = { { 2, 0, 59 } }
	local TZ = { { 2, 0, 14, COLON }, { 2, 0, 59 } }
	local Y4 = { { 4, 0, 14712 } }
	local Y5 = { { 5, 0, 14712 } }
	local YMD4_SHIFT = { { 4, 0, 14712, DASH }, { 2, 0, 12, DASH }, { 2, 0, 31 } }
	local YMD5_SHIFT = { { 5, 0, 14712, DASH }, { 2, 0, 12, DASH }, { 2, 0, 31 } }

	-- The number that all of s from i to j is, as sqlite3AtoF reads one: spaces around it, a
	-- sign, digits with at most one point, at least one digit, and an exponent with digits;
	-- nil for anything else. Takes time linear in the text's length.
	local function atof(s: string, i: number?, j: number?): number?
		local v = V.wholeNumber(sub(s, i or 1, j or #s))
		return if v == nil then nil else asReal(v)
	end

	------------------------------------------------------------------------------
	-- Calendar math

	local function computeJD(p)
		if p.validJD then
			return
		end
		local Y, M, D
		if p.validYMD then
			Y, M, D = p.Y, p.M, p.D
		else
			-- no date: 2000-01-01
			Y, M, D = 2000, 1, 1
		end
		if Y < -4713 or Y > 9999 or p.rawS then
			datetimeError(p)
			return
		end
		if M <= 2 then
			Y -= 1
			M += 12
		end
		local A = cdiv(Y, 100)
		local B = 2 - A + cdiv(A, 4)
		local X1 = cdiv(36525 * (Y + 4716), 100)
		local X2 = cdiv(306001 * (M + 1), 10000)
		p.iJD = trunc((X1 + X2 + D + B - 1524.5) * 86400000)
		p.validJD = true
		if p.validHMS then
			p.iJD += p.h * 3600000 + p.m * 60000 + trunc(p.s * 1000 + 0.5)
			if p.validTZ then
				p.iJD -= p.tz * 60000
				p.validYMD = false
				p.validHMS = false
				p.validTZ = false
			end
		end
	end

	local function computeYMD(p)
		if p.validYMD then
			return
		end
		if not p.validJD then
			p.Y, p.M, p.D = 2000, 1, 1
		elseif not validJulianDay(p.iJD) then
			datetimeError(p)
			return
		else
			local Z = floor((p.iJD + 43200000) / 86400000)
			local A = trunc((Z - 1867216.25) / 36524.25)
			A = Z + 1 + A - cdiv(A, 4)
			local B = A + 1524
			local C = trunc((B - 122.1) / 365.25)
			local D = cdiv(36525 * bit32.band(C, 32767), 100)
			local E = trunc((B - D) / 30.6001)
			local X1 = trunc(30.6001 * E)
			p.D = B - D - X1
			p.M = if E < 14 then E - 1 else E - 13
			p.Y = if p.M > 2 then C - 4716 else C - 4715
		end
		p.validYMD = true
	end

	local function computeHMS(p)
		if p.validHMS then
			return
		end
		computeJD(p)
		local dayMs = cmod(p.iJD + 43200000, 86400000)
		p.s = cmod(dayMs, 60000) / 1000.0
		local dayMin = cdiv(dayMs, 60000)
		p.m = cmod(dayMin, 60)
		p.h = cdiv(dayMin, 60)
		p.rawS = false
		p.validHMS = true
	end

	local function computeYMD_HMS(p)
		computeYMD(p)
		computeHMS(p)
	end

	local function setRawDateNumber(p, r: number)
		p.s = r
		p.rawS = true
		if r >= 0.0 and r < 5373484.5 then
			p.iJD = trunc(r * 86400000.0 + 0.5)
			p.validJD = true
		end
	end

	-- In a CHECK constraint, fails as SQLite does, as a row that passed could then break it.
	local function needImpure(p)
		if p.pure then
			fail("non-deterministic use of %s() in a CHECK constraint", p.pure)
		end
	end

	-- 'now': the server's clock, to the second, the same throughout one statement
	local function setNow(p): boolean
		needImpure(p)
		local ctx = run.ctx
		local jd = ctx and ctx.nowJD
		if not jd then
			jd = os.time() * 1000 + UNIX_JD
			if ctx then
				ctx.nowJD = jd
			end
		end
		p.iJD = jd
		p.validJD = true
		-- the time is UTC already, so a utc modifier leaves it
		p.tzSet = true
		clearYMD_HMS_TZ(p)
		return true
	end

	------------------------------------------------------------------------------
	-- Parsing time values

	local function parseTimezone(z: string, i: number, p): boolean
		while isspace(byte(z, i)) do
			i += 1
		end
		p.tz = 0
		local c = byte(z, i)
		local sgn
		if c == DASH then
			sgn = -1
		elseif c == 43 then -- +
			sgn = 1
		elseif c == 90 or c == 122 then -- Z, z
			i += 1
			p.tzSet = true
			while isspace(byte(z, i)) do
				i += 1
			end
			return i > #z
		else
			return c == nil
		end
		i += 1
		local n, v = getDigits(z, i, TZ)
		if n ~= 2 then
			return false
		end
		i += 5
		p.tz = sgn * (v[2] + v[1] * 60)
		p.tzSet = true
		while isspace(byte(z, i)) do
			i += 1
		end
		return i > #z
	end

	-- HH:MM, HH:MM:SS or HH:MM:SS.SSS, then a time zone, from position i
	local function parseHhMmSs(z: string, i: number, p): boolean
		local n, v = getDigits(z, i, HM)
		if n ~= 2 then
			return false
		end
		local h, m = v[1], v[2]
		i += 5
		local s, ms = 0, 0.0
		if byte(z, i) == COLON then
			i += 1
			local n2, v2 = getDigits(z, i, SS)
			if n2 ~= 1 then
				return false
			end
			s = v2[1]
			i += 2
			if byte(z, i) == 46 and isdigit(byte(z, i + 1)) then
				local scale = 1.0
				i += 1
				while isdigit(byte(z, i)) do
					ms = ms * 10.0 + (byte(z, i) :: number) - 48
					scale *= 10.0
					i += 1
				end
				ms /= scale
			end
		end
		p.validJD = false
		p.rawS = false
		p.validHMS = true
		p.h, p.m, p.s = h, m, s + ms
		if not parseTimezone(z, i, p) then
			return false
		end
		p.validTZ = p.tz ~= 0
		return true
	end

	-- [-]YYYY-MM-DD, then spaces or T's and a time, or nothing
	local function parseYyyyMmDd(z: string, p): boolean
		local i, neg = 1, false
		if byte(z, 1) == DASH then
			i, neg = 2, true
		end
		local n, v = getDigits(z, i, YMD)
		if n ~= 3 then
			return false
		end
		i += 10
		while isspace(byte(z, i)) or byte(z, i) == 84 do -- T
			i += 1
		end
		if parseHhMmSs(z, i, p) then
			-- the time is read
		elseif i > #z then
			p.validHMS = false
		else
			return false
		end
		p.validJD = false
		p.validYMD = true
		p.Y = if neg then -v[1] else v[1]
		p.M, p.D = v[2], v[3]
		if p.validTZ then
			computeJD(p)
		end
		return true
	end

	local function parseDateOrTime(z: string, p): boolean
		if parseYyyyMmDd(z, p) then
			return true
		elseif parseHhMmSs(z, 1, p) then
			return true
		end
		local l = lower(z)
		if l == "now" then
			return setNow(p)
		end
		local r = atof(z)
		if r ~= nil then
			setRawDateNumber(p, r)
			return true
		end
		if l == "subsec" or l == "subsecond" then
			p.useSubsec = true
			return setNow(p)
		end
		return false
	end

	------------------------------------------------------------------------------
	-- Time zones: localtime and utc, through lib_datetime

	local function zoneName(): string
		local db = run.db
		local o = db and db.options
		local z = (o and o.timeZone) or P.defaults.timeZone
		return if type(z) ~= "string" or z == "" then "UTC" else z
	end

	-- the wall clock offset, in seconds, of the database's zone at Unix time t; a time that
	-- isn't a number (seconds of more than 300 digits) fails as SQLite's localtime_r does
	local function offsetAt(t: number): number
		if t ~= t then
			fail("local time unavailable")
		end
		local ok, off = pcall(Time.offset, t, zoneName())
		if not ok then
			fail("%s", tostring(off))
		end
		return off
	end

	-- p, a UTC time, as the wall clock of the database's zone. As in SQLite, a time outside
	-- 1970 to 2037 is moved to a year with the same leap years inside that range for the
	-- offset, and moved back.
	local function toLocaltime(p)
		computeJD(p)
		local yearDiff = 0
		local t
		if p.iJD < 210866760000000 or p.iJD > 213014145600000 then
			local x = table.clone(p)
			computeYMD_HMS(x)
			yearDiff = (2000 + cmod(x.Y, 4)) - x.Y
			x.Y += yearDiff
			x.validJD = false
			computeJD(x)
			t = floor(x.iJD / 1000) - 210866760000
		else
			t = floor(p.iJD / 1000) - 210866760000
		end
		local wall = newDT()
		wall.iJD = (t + offsetAt(t)) * 1000 + UNIX_JD
		wall.validJD = true
		computeYMD_HMS(wall)
		p.Y = wall.Y - yearDiff
		p.M, p.D, p.h, p.m = wall.M, wall.D, wall.h, wall.m
		p.s = floor(wall.s) + cmod(p.iJD, 1000) * 0.001
		p.validYMD = true
		p.validHMS = true
		p.validJD = false
		p.rawS = false
		p.validTZ = false
		p.isError = false
	end

	------------------------------------------------------------------------------
	-- Modifiers

	-- the "+NNN unit" modifiers: the name, the largest NNN, and the seconds per unit; the
	-- limits are floats in SQLite, so they are rounded to single precision here too
	local function single(x: number): number
		return (string.unpack("<f", string.pack("<f", x)))
	end
	local XFORMS = {
		{ "second", single(4.6427e+14), 1.0 },
		{ "minute", single(7.7379e+12), 60.0 },
		{ "hour", single(1.2897e+11), 3600.0 },
		{ "day", single(5373485.0), 86400.0 },
		{ "month", single(176546.0), 2592000.0 },
		{ "year", single(14713.0), 31536000.0 },
	}

	-- months past 12 or before 1 carried into the year, as SQLite does
	local function carryMonths(p)
		local x = if p.M > 0 then cdiv(p.M - 1, 12) else cdiv(p.M - 12, 12)
		p.Y += x
		p.M -= x * 12
	end

	-- Applies modifier z (argument idx, from 1) to p; false when it isn't one.
	local function parseModifier(z: string, p, idx: number): boolean
		local c0 = byte(lower(sub(z, 1, 1)))
		local l = lower(z)
		if c0 == 97 then -- a: auto
			if l ~= "auto" or idx > 1 then
				return false
			end
			if not p.rawS or p.validJD then
				p.rawS = false
				return true
			elseif p.s >= -210866760000 and p.s <= 253402300799 then
				local r = p.s * 1000.0 + 210866760000000.0
				clearYMD_HMS_TZ(p)
				p.iJD = trunc(r + 0.5)
				p.validJD = true
				p.rawS = false
				return true
			end
			return false
		elseif c0 == 106 then -- j: julianday
			if l ~= "julianday" or idx > 1 then
				return false
			end
			if p.validJD and p.rawS then
				p.rawS = false
				return true
			end
			return false
		elseif c0 == 108 then -- l: localtime
			if l ~= "localtime" then
				return false
			end
			needImpure(p)
			toLocaltime(p)
			return true
		elseif c0 == 117 then -- u: unixepoch, utc
			if l == "unixepoch" and p.rawS then
				if idx > 1 then
					return false
				end
				local r = p.s * 1000.0 + 210866760000000.0
				if r >= 0.0 and r < 464269060800000.0 then
					clearYMD_HMS_TZ(p)
					p.iJD = trunc(r + 0.5)
					p.validJD = true
					p.rawS = false
					return true
				end
				return false
			elseif l == "utc" then
				needImpure(p)
				if not p.tzSet then
					computeJD(p)
					local orig = p.iJD
					local guess, err, cnt = orig, 0, 0
					repeat
						local new = newDT()
						guess -= err
						new.iJD = guess
						new.validJD = true
						toLocaltime(new)
						computeJD(new)
						err = new.iJD - orig
						cnt += 1
					until err == 0 or cnt >= 4
					resetDT(p)
					p.iJD = guess
					p.validJD = true
					p.tzSet = true
				end
				return true
			end
			return false
		elseif c0 == 119 then -- w: weekday N
			if sub(l, 1, 8) ~= "weekday " then
				return false
			end
			local r = atof(z, 9)
			if r == nil or r < 0 or r >= 7 or r ~= floor(r) then
				return false
			end
			computeYMD_HMS(p)
			p.validTZ = false
			p.validJD = false
			computeJD(p)
			local Zd = floor((p.iJD + 129600000) / 86400000) % 7
			if Zd > r then
				Zd -= 7
			end
			p.iJD += (r - Zd) * 86400000
			clearYMD_HMS_TZ(p)
			return true
		elseif c0 == 115 then -- s: start of ..., subsec
			if sub(l, 1, 9) ~= "start of " then
				if l == "subsec" or l == "subsecond" then
					p.useSubsec = true
					return true
				end
				return false
			end
			if not p.validJD and not p.validYMD and not p.validHMS then
				return false
			end
			local unit = sub(l, 10)
			computeYMD(p)
			p.validHMS = true
			p.h, p.m, p.s = 0, 0, 0.0
			p.rawS = false
			p.validTZ = false
			p.validJD = false
			if unit == "month" then
				p.D = 1
				return true
			elseif unit == "year" then
				p.M, p.D = 1, 1
				return true
			end
			return unit == "day"
		elseif c0 == 43 or c0 == DASH or isdigit(c0) then
			-- ch(k): the byte at 0-based position k, as the C code indexes
			local function ch(k: number): number?
				return byte(z, k + 1)
			end
			local n = 1
			while ch(n) do
				local c = ch(n)
				if c == COLON or isspace(c) then
					break
				end
				if c == DASH then
					if n == 5 and getDigits(z, 2, Y4) == 1 then
						break
					end
					if n == 6 and getDigits(z, 2, Y5) == 1 then
						break
					end
				end
				n += 1
			end
			local r = atof(z, 1, n)
			if r == nil then
				return false
			end
			local z2 = 0
			if ch(n) == DASH then
				-- (+|-)YYYY-MM-DD: years, months, and days, with an optional HH:MM after
				if c0 ~= 43 and c0 ~= DASH then
					return false
				end
				local cnt, v, shift
				if n == 5 then
					cnt, v = getDigits(z, 2, YMD4_SHIFT)
					shift = 0
				else
					cnt, v = getDigits(z, 2, YMD5_SHIFT)
					shift = 1
				end
				if cnt ~= 3 then
					return false
				end
				local Y, Mo, D = v[1], v[2], v[3]
				if Mo >= 12 or D >= 31 then
					return false
				end
				computeYMD_HMS(p)
				p.validJD = false
				if c0 == DASH then
					p.Y -= Y
					p.M -= Mo
					D = -D
				else
					p.Y += Y
					p.M += Mo
				end
				carryMonths(p)
				computeJD(p)
				p.validHMS = false
				p.validYMD = false
				p.iJD += D * 86400000
				if ch(11 + shift) == nil then
					return true
				end
				if isspace(ch(11 + shift)) and getDigits(z, 13 + shift, HM) == 2 then
					z2 = 12 + shift
					n = 2
				else
					return false
				end
			end
			if ch(z2 + n) == COLON then
				-- (+|-)HH:MM:SS.SSS: added to the time
				local start = z2
				if not isdigit(ch(start)) then
					start += 1
				end
				local tx = newDT()
				if not parseHhMmSs(z, start + 1, tx) then
					return false
				end
				computeJD(tx)
				tx.iJD -= 43200000
				local day = cdiv(tx.iJD, 86400000)
				tx.iJD -= day * 86400000
				if c0 == DASH then
					tx.iJD = -tx.iJD
				end
				computeJD(p)
				clearYMD_HMS_TZ(p)
				p.iJD += tx.iJD
				return true
			end
			-- "+NNN unit"
			local k = n
			while isspace(ch(k)) do
				k += 1
			end
			local rest = lower(sub(z, k + 1))
			local len = #rest
			if len > 10 or len < 3 then
				return false
			end
			if byte(rest, len) == 115 then -- s
				len -= 1
			end
			computeJD(p)
			local rounder = if r < 0 then -0.5 else 0.5
			local ok = false
			for i, xf in XFORMS do
				if #xf[1] == len and sub(rest, 1, len) == xf[1] and r > -xf[2] and r < xf[2] then
					if i == 5 then
						computeYMD_HMS(p)
						p.M += trunc(r)
						carryMonths(p)
						p.validJD = false
						r -= trunc(r)
					elseif i == 6 then
						local y = trunc(r)
						computeYMD_HMS(p)
						p.Y += y
						p.validJD = false
						r -= trunc(r)
					end
					computeJD(p)
					p.iJD += trunc(r * 1000.0 * xf[3] + rounder)
					ok = true
					break
				end
			end
			clearYMD_HMS_TZ(p)
			return ok
		end
		return false
	end

	------------------------------------------------------------------------------
	-- The functions

	-- Reads the time value a[from] and the modifiers after it, up to a[to], into p; false for
	-- NULL. With no time value, the time is 'now'.
	local function isDate(a, from: number, to: number, p): boolean
		resetDT(p)
		if to < from then
			return setNow(p)
		end
		local v = a[from]
		if v == NULL then
			return false
		end
		local t = typeof(v)
		if t == "integer" or t == "number" or t == "boolean" then
			setRawDateNumber(p, asReal(numeric(v)))
		elseif not parseDateOrTime(textArg(v), p) then
			return false
		end
		for i = from + 1, to do
			local m = a[i]
			if m == NULL or not parseModifier(textArg(m), p, i - from) then
				return false
			end
		end
		computeJD(p)
		if p.isError or not validJulianDay(p.iJD) then
			return false
		end
		if to == from and p.validYMD and p.D > 28 then
			-- normalize a day past the month's end: 2023-02-31 is 2023-03-03
			p.validYMD = false
		end
		return true
	end

	local function two(n: number): string
		return format("%02d", n)
	end

	local function yearText(Y: number): string
		local a = math.abs(Y)
		return (if Y < 0 then "-" else "") .. format("%04d", a % 10000)
	end

	local function dateText(x): string
		return yearText(x.Y) .. "-" .. two(x.M % 100) .. "-" .. two(x.D % 100)
	end

	local function timeText(x): string
		local t = two(x.h % 100) .. ":" .. two(x.m % 100) .. ":"
		if x.useSubsec then
			local s = trunc(1000.0 * x.s + 0.5)
			return t .. two(cdiv(s, 1000) % 100) .. "." .. format("%03d", s % 1000)
		end
		return t .. two(trunc(x.s) % 100)
	end

	local function unixSeconds(x)
		return floor(x.iJD / 1000) - 210866760000
	end

	defFunc("julianday", 0, nil, function(a, n, pure)
		local x = newDT(pure)
		if not isDate(a, 1, n, x) then
			return NULL
		end
		computeJD(x)
		return x.iJD / 86400000.0
	end)

	defFunc("unixepoch", 0, nil, function(a, n, pure)
		local x = newDT(pure)
		if not isDate(a, 1, n, x) then
			return NULL
		end
		computeJD(x)
		if x.useSubsec then
			return (x.iJD - UNIX_JD) / 1000.0
		end
		return toInt(unixSeconds(x))
	end)

	local function datetimeOf(a, n, pure: string?)
		local x = newDT(pure)
		if not isDate(a, 1, n, x) then
			return NULL
		end
		computeYMD_HMS(x)
		return dateText(x) .. " " .. timeText(x)
	end
	defFunc("datetime", 0, nil, datetimeOf)

	local function timeOf(a, n, pure: string?)
		local x = newDT(pure)
		if not isDate(a, 1, n, x) then
			return NULL
		end
		computeHMS(x)
		return timeText(x)
	end
	defFunc("time", 0, nil, timeOf)

	local function dateOf(a, n, pure: string?)
		local x = newDT(pure)
		if not isDate(a, 1, n, x) then
			return NULL
		end
		computeYMD(x)
		return dateText(x)
	end
	defFunc("date", 0, nil, dateOf)

	defFunc("current_timestamp", 0, 0, function()
		return datetimeOf({}, 0)
	end)
	defFunc("current_time", 0, 0, function()
		return timeOf({}, 0)
	end)
	defFunc("current_date", 0, 0, function()
		return dateOf({}, 0)
	end)

	defFunc("strftime", 0, nil, function(a, n, pure)
		if n == 0 or a[1] == NULL then
			return NULL
		end
		local fmt = textArg(a[1])
		local x = newDT(pure)
		if not isDate(a, 2, n, x) then
			return NULL
		end
		computeJD(x)
		computeYMD_HMS(x)
		local out, size = {}, 0
		local function put(s: string)
			size += #s
			checkSize(size)
			out[#out + 1] = s
		end
		local i, j, len = 1, 1, #fmt
		while i <= len do
			if byte(fmt, i) ~= 37 then -- %
				i += 1
				continue
			end
			if j < i then
				put(sub(fmt, j, i - 1))
			end
			i += 1
			j = i + 1
			local cf = sub(fmt, i, i)
			if cf == "d" then
				put(format("%02d", x.D))
			elseif cf == "e" then
				put(format("%2d", x.D))
			elseif cf == "f" then
				local s = x.s
				if s > 59.999 then
					s = 59.999
				end
				put(format("%06.3f", s))
			elseif cf == "F" then
				put(format("%04d-%02d-%02d", x.Y, x.M, x.D))
			elseif cf == "H" then
				put(format("%02d", x.h))
			elseif cf == "k" then
				put(format("%2d", x.h))
			elseif cf == "I" or cf == "l" then
				local h = x.h
				if h > 12 then
					h -= 12
				end
				if h == 0 then
					h = 12
				end
				put(format(if cf == "I" then "%02d" else "%2d", h))
			elseif cf == "W" or cf == "j" then
				local y = table.clone(x)
				y.validJD = false
				y.M, y.D = 1, 1
				computeJD(y)
				local nDay = cdiv(x.iJD - y.iJD + 43200000, 86400000)
				if cf == "W" then
					-- 0 for Monday to 6 for Sunday
					local wd = floor((x.iJD + 43200000) / 86400000) % 7
					put(format("%02d", cdiv(nDay + 7 - wd, 7)))
				else
					put(format("%03d", nDay + 1))
				end
			elseif cf == "J" then
				put(format("%.16g", x.iJD / 86400000.0))
			elseif cf == "m" then
				put(format("%02d", x.M))
			elseif cf == "M" then
				put(format("%02d", x.m))
			elseif cf == "p" or cf == "P" then
				local pm = x.h >= 12
				if cf == "p" then
					put(if pm then "PM" else "AM")
				else
					put(if pm then "pm" else "am")
				end
			elseif cf == "R" then
				put(format("%02d:%02d", x.h, x.m))
			elseif cf == "s" then
				if x.useSubsec then
					put(format("%.3f", (x.iJD - UNIX_JD) / 1000.0))
				else
					put(format("%d", unixSeconds(x)))
				end
			elseif cf == "S" then
				put(format("%02d", trunc(x.s)))
			elseif cf == "T" then
				put(format("%02d:%02d:%02d", x.h, x.m, trunc(x.s)))
			elseif cf == "u" or cf == "w" then
				local c = floor((x.iJD + 129600000) / 86400000) % 7
				if c == 0 and cf == "u" then
					c = 7
				end
				put(tostring(c))
			elseif cf == "Y" then
				put(format("%04d", x.Y))
			elseif cf == "%" then
				put("%")
			else
				-- an unknown specifier, or a % at the end
				return NULL
			end
			i += 1
		end
		if j < i then
			put(sub(fmt, j, i - 1))
		end
		return table.concat(out)
	end)

	defFunc("timediff", 2, 2, function(a, _, pure)
		local d1, d2 = newDT(pure), newDT(pure)
		if not isDate(a, 1, 1, d1) or not isDate(a, 2, 2, d2) then
			return NULL
		end
		computeYMD_HMS(d1)
		computeYMD_HMS(d2)
		local sign, Y, Mo
		if d1.iJD >= d2.iJD then
			sign = "+"
			Y = d1.Y - d2.Y
			if Y ~= 0 then
				d2.Y = d1.Y
				d2.validJD = false
				computeJD(d2)
			end
			Mo = d1.M - d2.M
			if Mo < 0 then
				Y -= 1
				Mo += 12
			end
			if Mo ~= 0 then
				d2.M = d1.M
				d2.validJD = false
				computeJD(d2)
			end
			while d1.iJD < d2.iJD do
				Mo -= 1
				if Mo < 0 then
					Mo = 11
					Y -= 1
				end
				d2.M -= 1
				if d2.M < 1 then
					d2.M = 12
					d2.Y -= 1
				end
				d2.validJD = false
				computeJD(d2)
			end
			d1.iJD -= d2.iJD
		else
			sign = "-"
			Y = d2.Y - d1.Y
			if Y ~= 0 then
				d2.Y = d1.Y
				d2.validJD = false
				computeJD(d2)
			end
			Mo = d2.M - d1.M
			if Mo < 0 then
				Y -= 1
				Mo += 12
			end
			if Mo ~= 0 then
				d2.M = d1.M
				d2.validJD = false
				computeJD(d2)
			end
			while d1.iJD > d2.iJD do
				Mo -= 1
				if Mo < 0 then
					Mo = 11
					Y -= 1
				end
				d2.M += 1
				if d2.M > 12 then
					d2.M = 1
					d2.Y += 1
				end
				d2.validJD = false
				computeJD(d2)
			end
			d1.iJD = d2.iJD - d1.iJD
		end
		-- the difference counted from 0000-01-01 00:00:00
		d1.iJD += 148699540800000
		clearYMD_HMS_TZ(d1)
		computeYMD_HMS(d1)
		return format("%s%04d-%02d-%02d %02d:%02d:%06.3f", sign, Y, Mo, d1.D - 1, d1.h, d1.m, d1.s)
	end)

	-- Whether a call to a date function reads the clock: when its time value is missing, or
	-- isn't a literal, or is 'now', 'subsec', or 'subsecond'. With sure set, one that isn't a
	-- literal doesn't count, as it may not.
	local function readsClock(n, sure: boolean?): boolean
		local name = n.name
		if string.sub(name, 1, 8) == "current_" then
			return true
		end
		local first = if name == "strftime" then 2 else 1
		local last = if name == "timediff" then 2 else first
		for i = first, last do
			local arg = n.args[i]
			if arg == nil or (arg.k ~= "lit" and not sure) then
				return true
			end
			local v = arg.v
			if type(v) == "string" then
				local l = lower(v)
				if l == "now" or l == "subsec" or l == "subsecond" then
					return true
				end
			end
		end
		return false
	end

	-- 'now' and the time zone stay the same throughout a statement, so each function gives
	-- one value there for the same arguments
	for name in DATE_FUNCS do
		F.VOLATILE[name] = readsClock
		F.NEEDS[name] = needDatetime
		F.STABLE[name] = true
	end

	return {
		setDatetime = setDatetime,
	}
end

return M
