--!strict
-- Dates and time zones: Unix time to calendar parts in any IANA zone and back, ISO 8601
-- parsing and output, the base Format Date gate's placeholders, and calendar arithmetic.
--
-- Times are seconds since 1970-01-01 00:00:00 UTC, as os.time() and the Get Unix Epoch gate
-- give them. The calendar is the proleptic Gregorian one, years 1 to 9999. Zone lookups
-- follow Python's zoneinfo on the same tzdata release (see tests/), so gaps and folds come
-- out the same: a wall time that happens twice picks the earlier instant unless fold = 1, and
-- one that never happens (clocks went forward) is read with the offset from before the
-- change.
--
-- server/time.luau ports the time zone lookups of CPython's zoneinfo module (Lib/zoneinfo and
-- Modules/_zoneinfo.c): reading a zone's transitions and POSIX TZ rule, local transition times
-- for each fold (_ts_to_local), the lookup of a local time (_find_trans), the lookup of a UTC
-- time (fromutc), and the calendar helpers they use. CPython is at
-- https://github.com/python/cpython.
--
-- Summary of the changes: the code is rewritten in Luau; it reads lib_datetime's own compact
-- zone table (server/zones.luau) in place of TZif files; zones are cached by name; and the
-- results are returned as lib_datetime's tables and errors.
--
-- CPython is under the Python Software Foundation License Version 2:
--
-- PYTHON SOFTWARE FOUNDATION LICENSE VERSION 2
-- --------------------------------------------
--
-- 1. This LICENSE AGREEMENT is between the Python Software Foundation
-- ("PSF"), and the Individual or Organization ("Licensee") accessing and
-- otherwise using this software ("Python") in source or binary form and
-- its associated documentation.
--
-- 2. Subject to the terms and conditions of this License Agreement, PSF hereby
-- grants Licensee a nonexclusive, royalty-free, world-wide license to reproduce,
-- analyze, test, perform and/or display publicly, prepare derivative works,
-- distribute, and otherwise use Python alone or in any derivative version,
-- provided, however, that PSF's License Agreement and PSF's notice of copyright,
-- i.e., "Copyright (c) 2001 Python Software Foundation; All Rights Reserved"
-- are retained in Python alone or in any derivative version prepared by Licensee.
--
-- 3. In the event Licensee prepares a derivative work that is based on
-- or incorporates Python or any part thereof, and wants to make
-- the derivative work available to others as provided herein, then
-- Licensee hereby agrees to include in any such work a brief summary of
-- the changes made to Python.
--
-- 4. PSF is making Python available to Licensee on an "AS IS"
-- basis.  PSF MAKES NO REPRESENTATIONS OR WARRANTIES, EXPRESS OR
-- IMPLIED.  BY WAY OF EXAMPLE, BUT NOT LIMITATION, PSF MAKES NO AND
-- DISCLAIMS ANY REPRESENTATION OR WARRANTY OF MERCHANTABILITY OR FITNESS
-- FOR ANY PARTICULAR PURPOSE OR THAT THE USE OF PYTHON WILL NOT
-- INFRINGE ANY THIRD PARTY RIGHTS.
--
-- 5. PSF SHALL NOT BE LIABLE TO LICENSEE OR ANY OTHER USERS OF PYTHON
-- FOR ANY INCIDENTAL, SPECIAL, OR CONSEQUENTIAL DAMAGES OR LOSS AS
-- A RESULT OF MODIFYING, DISTRIBUTING, OR OTHERWISE USING PYTHON,
-- OR ANY DERIVATIVE THEREOF, EVEN IF ADVISED OF THE POSSIBILITY THEREOF.
--
-- 6. This License Agreement will automatically terminate upon a material
-- breach of its terms and conditions.
--
-- 7. Nothing in this License Agreement shall be deemed to create any
-- relationship of agency, partnership, or joint venture between PSF and
-- Licensee.  This License Agreement does not grant permission to use PSF
-- trademarks or trade name in a trademark sense to endorse or promote
-- products or services of Licensee, or any third party.
--
-- 8. By copying, installing or otherwise using Python, Licensee
-- agrees to be bound by the terms and conditions of this License
-- Agreement.

local Helpers = require("@lib_helpers/server/api")
local Zones = require("./zones")

local Time = {}

Time.TZDATA = Zones.version

-- Seconds between 0001-01-01 and 9999-12-31 23:59:59, UTC.
Time.MIN = -62135596800
Time.MAX = 253402300799

local MAX_ZONE_NAME = 64
local MAX_TEXT = 256
local MAX_FORMAT = 4096

--------------------------------------------------------------------------------
-- errors

export type Error = { code: string, message: string }

local ErrorMeta = {
	__tostring = function(e: any): string
		return e.message
	end,
}

-- code: "zone", "range", "syntax", "limit" or "type"
local function fail(code: string, message: string): never
	error(setmetatable({ code = code, message = message }, ErrorMeta), 0)
end
Time.fail = fail

function Time.isError(v: any): boolean
	return type(v) == "table" and getmetatable(v) == ErrorMeta
end

--------------------------------------------------------------------------------
-- calendar

local DAYS_IN_MONTH = { 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 }
-- days before each month in a common year
local DAYS_BEFORE = { 0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334 }

local function isLeap(y: number): boolean
	return y % 4 == 0 and (y % 100 ~= 0 or y % 400 == 0)
end

local function daysIn(y: number, m: number): number
	if m == 2 and isLeap(y) then
		return 29
	end
	return DAYS_IN_MONTH[m]
end

-- days from 1970-01-01 to y-m-d. daysFromCivil and civilFromDays are Howard Hinnant's
-- days_from_civil and civil_from_days (public domain):
-- https://howardhinnant.github.io/date_algorithms.html
local function daysFromCivil(y: number, m: number, d: number): number
	if m <= 2 then
		y -= 1
	end
	local era = y // 400
	local yoe = y - era * 400
	local mp = (m + 9) % 12
	local doy = (153 * mp + 2) // 5 + d - 1
	local doe = yoe * 365 + yoe // 4 - yoe // 100 + doy
	return era * 146097 + doe - 719468
end

local function civilFromDays(z: number): (number, number, number)
	z += 719468
	local era = z // 146097
	local doe = z - era * 146097
	local yoe = (doe - doe // 1460 + doe // 36524 - doe // 146096) // 365
	local doy = doe - (365 * yoe + yoe // 4 - yoe // 100)
	local mp = (5 * doy + 2) // 153
	local d = doy - (153 * mp + 2) // 5 + 1
	local m = if mp < 10 then mp + 3 else mp - 9
	local y = yoe + era * 400
	if m <= 2 then
		y += 1
	end
	return y, m, d
end

-- 0 = Sunday
local function weekdayOf(days: number): number
	return (days + 4) % 7
end

local function yearDay(y: number, m: number, d: number): number
	return DAYS_BEFORE[m] + d + (if m > 2 and isLeap(y) then 1 else 0)
end

-- year and month as numbers; the game's integer type converts
local function number(v: any): any
	return if typeof(v) == "integer" then integer.tonumber(v) else v
end

Time.isLeapYear = function(year: number): boolean
	year = number(year)
	if type(year) ~= "number" then
		fail("type", "Year must be a number")
	end
	return isLeap(year)
end
Time.daysInMonth = function(year: number, month: number): number
	year, month = number(year), number(month)
	if type(year) ~= "number" then
		fail("type", "Year must be a number")
	end
	if type(month) ~= "number" or month ~= month // 1 or month < 1 or month > 12 then
		fail("range", "Month must be a whole number from 1 to 12")
	end
	return daysIn(year, month)
end
Time._daysFromCivil = daysFromCivil
Time._civilFromDays = civilFromDays

--------------------------------------------------------------------------------
-- zones: a port of CPython's zoneinfo lookups over the generated table

type TTInfo = { utoff: number, dst: boolean, abbr: string }

type Rule = {
	std: TTInfo,
	dstInfo: TTInfo,
	dstDiff: number,
	start: { any },
	finish: { any },
}

export type Zone = {
	name: string,
	fixed: TTInfo?,
	transUtc: { number },
	transLocal0: { number },
	transLocal1: { number },
	ttinfos: { TTInfo },
	before: TTInfo?,
	after: TTInfo?,
	rule: Rule?,
}

local ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local DIGIT: { [number]: number } = {}
for i = 1, #ALPHABET do
	DIGIT[string.byte(ALPHABET, i)] = i - 1
end

local function unzig(v: number): number
	if v % 2 == 0 then
		return v // 2
	end
	return -(v + 1) // 2
end

local EPOCHORDINAL = 719163

-- days between 1970-01-01 and year-01-01, minus one (CPython's _post_epoch_days_before_year)
local function daysBeforeYear(year: number): number
	local y = year - 1
	return y * 365 + y // 4 - y // 100 + y // 400 - EPOCHORDINAL
end

-- a POSIX TZ rule date: M m.w.d, J n or n, with a time of day
local function ruleEpoch(r: { any }, year: number): number
	local secs = r[5] * 3600 + r[6] * 60 + r[7]
	if r[1] == "M" then
		local m, w, d = r[2], r[3], r[4]
		local first = weekdayOf(daysFromCivil(year, m, 1)) -- 0 = Sunday
		-- CPython: calendar weekday (0 = Monday) + 1 is the same as Sunday = 0, mod 7
		local monthDay = (d - first) % 7 + 1
		monthDay += (w - 1) * 7
		if monthDay > daysIn(year, m) then
			monthDay -= 7
		end
		local ordinal = daysBeforeYear(year)
			+ DAYS_BEFORE[m]
			+ (if m > 2 and isLeap(year) then 1 else 0)
			+ monthDay
		return ordinal * 86400 + secs
	end
	local d = r[2]
	if r[1] == "J" and d >= 59 and isLeap(year) then
		d += 1
	end
	return (daysBeforeYear(year) + d) * 86400 + secs
end

local function parseTzDelta(s: string, i: number): (number?, number)
	local sign, h, rest = string.match(s, "^([+-]?)(%d%d?%d?)()", i)
	if not h then
		return nil, i
	end
	local hh = tonumber(h) :: number
	local mm, ss = 0, 0
	local j = rest :: number
	local m2, r2 = string.match(s, "^:(%d%d)()", j)
	if m2 then
		mm = tonumber(m2) :: number
		j = r2 :: number
		local s2, r3 = string.match(s, "^:(%d%d)()", j)
		if s2 then
			ss = tonumber(s2) :: number
			j = r3 :: number
		end
	end
	local total = hh * 3600 + mm * 60 + ss
	if sign ~= "-" then
		total = 0 - total -- not -total, which makes 0 into -0
	end
	return total, j
end

local function parseAbbr(s: string, i: number, std: boolean): (string?, number)
	if string.sub(s, i, i) == "<" then
		local name, j = string.match(s, "^<([%w+-]+)>()", i)
		if not name then
			return nil, i
		end
		return name, j :: number
	end
	local name, j = string.match(s, if std then "^([^<0-9:.+-]+)()" else "^([^0-9:.+-]+)()", i)
	if not name then
		return nil, i
	end
	return name, j :: number
end

local function parseRuleDate(s: string): { any }
	local date, time = string.match(s, "^([^/]*)/?(.*)$")
	assert(date)
	local r: { any }
	if string.sub(date, 1, 1) == "M" then
		local m, w, d = string.match(date, "^M(%d%d?)%.(%d).(%d)$")
		assert(m, "bad rule date " .. s)
		r = { "M", tonumber(m), tonumber(w), tonumber(d), 2, 0, 0 }
	elseif string.sub(date, 1, 1) == "J" then
		r = { "J", assert(tonumber(string.sub(date, 2))), 0, 0, 2, 0, 0 }
	else
		r = { "N", assert(tonumber(date)), 0, 0, 2, 0, 0 }
	end
	if time and time ~= "" then
		local sign, h, m, sec = string.match(time, "^([+-]?)(%d+):?(%d*):?(%d*)$")
		assert(h, "bad rule time " .. s)
		local hh, mm, ss = tonumber(h) :: number, tonumber(m) or 0, tonumber(sec) or 0
		if sign == "-" then
			hh, mm, ss = -hh, -mm, -ss
		end
		r[5], r[6], r[7] = hh, mm, ss
	end
	return r
end

-- Returns a Rule, or a fixed TTInfo when the string has no daylight saving part.
local function parseTzStr(s: string): (Rule?, TTInfo?)
	local offsetStr, rest = string.match(s, "^([^,]*),?(.*)$")
	assert(offsetStr)
	local std, i = parseAbbr(offsetStr, 1, true)
	assert(std, "bad TZ string " .. s)
	local stdOff, dstName, dstOff = 0, nil, nil
	if i <= #offsetStr then
		local off, j = parseTzDelta(offsetStr, i)
		if off then
			stdOff, i = off, j
		end
		if i <= #offsetStr then
			dstName, i = parseAbbr(offsetStr, i, false)
			if i <= #offsetStr then
				dstOff, i = parseTzDelta(offsetStr, i)
			end
		end
	end
	if not dstName then
		return nil, { utoff = stdOff, dst = false, abbr = std :: string }
	end
	local dOff = dstOff or (stdOff + 3600)
	local a, b = string.match(rest :: string, "^([^,]*),(.*)$")
	assert(a and b, "bad TZ rule " .. s)
	local diff = dOff - stdOff
	return {
		std = { utoff = stdOff, dst = false, abbr = std :: string },
		dstInfo = { utoff = dOff, dst = diff ~= 0, abbr = dstName :: string },
		dstDiff = diff,
		start = parseRuleDate(a),
		finish = parseRuleDate(b),
	},
		nil
end

local function ruleInfo(r: Rule, ts: number, year: number, fold: number): TTInfo
	local start, finish = ruleEpoch(r.start, year), ruleEpoch(r.finish, year)
	if (fold == 1) == (r.dstDiff >= 0) then
		finish -= r.dstDiff
	else
		start += r.dstDiff
	end
	local isdst
	if start < finish then
		isdst = start <= ts and ts < finish
	else
		isdst = not (finish <= ts and ts < start)
	end
	return if isdst then r.dstInfo else r.std
end

local function ruleFromUtc(r: Rule, ts: number, year: number): (TTInfo, number)
	local start, finish = ruleEpoch(r.start, year), ruleEpoch(r.finish, year)
	start -= r.std.utoff
	finish -= r.dstInfo.utoff
	local isdst
	if start < finish then
		isdst = start <= ts and ts < finish
	else
		isdst = not (finish <= ts and ts < start)
	end
	local a0, a1
	if r.dstDiff > 0 then
		a0, a1 = finish, finish + r.dstDiff
	else
		a0, a1 = start, start - r.dstDiff
	end
	local fold = if a0 <= ts and ts < a1 then 1 else 0
	return if isdst then r.dstInfo else r.std, fold
end

local function decode(name: string, s: string): Zone
	local typesS, abbrS, transS, footer = string.match(s, "^([^|]*)|([^|]*)|([^|]*)|(.*)$")
	assert(typesS and abbrS and transS and footer, "bad zone data")
	local abbrs = string.split(abbrS, ",")
	local types: { TTInfo } = {}
	for _, t in string.split(typesS, ";") do
		local u, d, a = string.match(t, "^(-?%d+),(%d),(%d+)$")
		table.insert(types, {
			utoff = tonumber(u) :: number,
			dst = d == "1",
			abbr = abbrs[(tonumber(a) :: number) + 1],
		})
	end
	local transUtc, ttinfos, idx = {}, {}, {}
	local prev, p, n = 0, 1, #transS
	while p <= n do
		local v, scale = 0, 1
		while true do
			local c = DIGIT[string.byte(transS, p)]
			p += 1
			if c >= 32 then
				v += (c - 32) * scale
				scale *= 32
			else
				v += c * scale
				break
			end
		end
		local gap = if v % 2 == 0 then unzig(v // 2) * 60 else unzig((v - 1) // 2)
		prev += gap
		table.insert(transUtc, prev)
		local ti = DIGIT[string.byte(transS, p)] + 1
		p += 1
		table.insert(idx, ti)
		table.insert(ttinfos, types[ti])
	end
	-- transition times in local time, for each fold (CPython's _ts_to_local)
	local l0, l1 = {}, {}
	if #transUtc > 0 then
		local o0, o1
		if #types > 1 then
			o0, o1 = types[1].utoff, types[idx[1]].utoff
			if o1 > o0 then
				o0, o1 = o1, o0
			end
		else
			o0, o1 = types[1].utoff, types[1].utoff
		end
		l0[1], l1[1] = transUtc[1] + o0, transUtc[1] + o1
		for i = 2, #transUtc do
			o0, o1 = types[idx[i - 1]].utoff, types[idx[i]].utoff
			if o1 > o0 then
				o0, o1 = o1, o0
			end
			l0[i], l1[i] = transUtc[i] + o0, transUtc[i] + o1
		end
	end
	local before: TTInfo? = nil
	for _, t in types do
		if not t.dst then
			before = t
			break
		end
	end
	if not before then
		before = types[1]
	end
	local rule, after = nil, nil
	if footer ~= "" then
		rule, after = parseTzStr(footer)
	else
		after = if #ttinfos > 0 then ttinfos[#ttinfos] else types[#types]
	end
	return {
		name = name,
		transUtc = transUtc,
		transLocal0 = l0,
		transLocal1 = l1,
		ttinfos = ttinfos,
		before = before,
		after = after,
		rule = rule,
	}
end

-- count of list entries <= x (bisect_right)
local function bisectRight(list: { number }, x: number): number
	local lo, hi = 1, #list + 1
	while lo < hi do
		local mid = (lo + hi) // 2
		if list[mid] <= x then
			lo = mid + 1
		else
			hi = mid
		end
	end
	return lo - 1
end

-- the local time type in effect at local timestamp ts (CPython's _find_trans)
local function findTrans(z: Zone, ts: number, year: number, fold: number): TTInfo
	if z.fixed then
		return z.fixed
	end
	local lt = if fold == 1 then z.transLocal1 else z.transLocal0
	local n = #lt
	if n > 0 and ts < lt[1] then
		return z.before :: TTInfo
	elseif n == 0 or ts > lt[n] then
		if z.rule then
			return ruleInfo(z.rule, ts, year, fold)
		end
		return z.after :: TTInfo
	end
	return z.ttinfos[bisectRight(lt, ts)]
end

-- the local time type and fold at UTC timestamp ts (CPython's fromutc, as its C module
-- does it: just after the last listed transition, the fold is against that transition)
local function fromUtc(z: Zone, ts: number, utcYear: number): (TTInfo, number)
	if z.fixed then
		return z.fixed, 0
	end
	local tr = z.transUtc
	local n = #tr
	if n >= 1 and ts < tr[1] then
		return z.before :: TTInfo, 0
	elseif n == 0 or ts > tr[n] then
		local tti, fold
		if z.rule then
			tti, fold = ruleFromUtc(z.rule, ts, utcYear)
		else
			tti, fold = z.after :: TTInfo, 0
		end
		if n > 0 then
			local prev = if n == 1 then z.before :: TTInfo else z.ttinfos[n - 1]
			local diff = prev.utoff - tti.utoff
			if diff > 0 and ts < tr[n] + diff then
				fold = 1
			end
		end
		return tti, fold
	end
	local idx = bisectRight(tr, ts)
	local prev, tti
	if idx >= 2 then
		prev, tti = z.ttinfos[idx - 1], z.ttinfos[idx]
	else
		prev, tti = z.before :: TTInfo, z.ttinfos[1]
	end
	local shift = prev.utoff - tti.utoff
	return tti, if shift > ts - tr[idx] then 1 else 0
end

-- Decoded zones by canonical name: the IANA name, or a fixed offset's label such as
-- "+05:30". At most one per zone in the table and one per offset.
local zones: { [string]: Zone } = {}
-- The text callers passed, such as "america/new_york" or "+0530", to its zone. Spellings
-- share the zone they name; past 1,024 spellings the map starts again.
local aliases = Helpers.cache({ count = 1024 })
local lowerNames: { [string]: string }? = nil

-- The offset in seconds and the label of a fixed-offset zone name, or nil.
local function fixedOffset(name: string): (number?, string?)
	local sign, h, m = string.match(name, "^([+-])(%d%d):?(%d%d)$")
	if not sign then
		sign, h = string.match(name, "^([+-])(%d%d)$")
		m = "00"
	end
	if not sign then
		return nil, nil
	end
	local hh, mm = tonumber(h) :: number, tonumber(m) :: number
	if hh > 23 or mm > 59 then
		return nil, nil
	end
	local off = (hh * 3600 + mm * 60) * (if sign == "-" then -1 else 1)
	return off, string.format("%s%02d:%02d", if off < 0 then "-" else "+", hh, mm)
end

local function fixedZone(off: number, label: string): Zone
	return {
		name = label,
		fixed = { utoff = off, dst = false, abbr = label },
		transUtc = {},
		transLocal0 = {},
		transLocal1 = {},
		ttinfos = {},
	}
end

-- Finds a zone by IANA name (exact, else ignoring case), "" or "UTC", or a fixed offset
-- such as "+05:30", "-0800" or "+09". Raises a "zone" error for anything else.
function Time.zone(name: string?): Zone
	if name == nil or name == "" then
		name = "UTC"
	end
	if type(name) ~= "string" then
		fail("type", "Zone must be a string")
	end
	local key = name :: string
	local hit = aliases:get(key)
	if hit then
		return hit
	end
	if #key > MAX_ZONE_NAME then
		fail("zone", "Unknown time zone (names are at most 64 characters)")
	end
	local canonical: string? = if Zones.names[key] then key else nil
	if not canonical then
		if not lowerNames then
			local map = {}
			for k in Zones.names do
				map[string.lower(k)] = k
			end
			lowerNames = map
		end
		canonical = (lowerNames :: { [string]: string })[string.lower(key)]
	end
	local z: Zone?
	if canonical then
		z = zones[canonical]
		if not z then
			z = decode(canonical, Zones.data[Zones.names[canonical]])
			zones[canonical] = z :: Zone
		end
	else
		local off, label = fixedOffset(key)
		if not off then
			fail(
				"zone",
				'Unknown time zone "'
					.. key
					.. '"; use a name such as America/New_York, UTC or +05:30'
			)
		end
		z = zones[label :: string]
		if not z then
			z = fixedZone(off :: number, label :: string)
			zones[label :: string] = z :: Zone
		end
	end
	aliases:set(key, z, 0)
	return z :: Zone
end

-- Whether name is a zone Time.zone accepts.
function Time.isZone(name: string): boolean
	return (pcall(Time.zone, name))
end

-- Every IANA zone name in the table, sorted.
function Time.zones(): { string }
	local list = {}
	for k in Zones.names do
		table.insert(list, k)
	end
	table.sort(list)
	return list
end

-- Drops decoded zones (they are decoded again on use).
function Time.clearCache()
	zones = {}
	aliases:clear()
	lowerNames = nil
end

--------------------------------------------------------------------------------
-- parts

export type Parts = {
	year: number,
	month: number,
	day: number,
	hour: number,
	minute: number,
	second: number,
	weekday: number,
	yearDay: number,
	offset: number,
	dst: boolean,
	abbreviation: string,
	fold: number,
	zone: string,
}

local function checkTime(t: any, what: string?): number
	if typeof(t) == "integer" then
		t = integer.tonumber(t)
	end
	if type(t) ~= "number" or t ~= t then
		fail("type", (what or "Time") .. " must be a number")
	end
	if t < Time.MIN or t > Time.MAX + 0.999999 then
		fail("range", (what or "Time") .. " is outside years 1 to 9999")
	end
	return t
end

-- Splits time t (seconds, rounded down) into calendar parts in zone (default UTC).
function Time.parts(t: number, zone: string?): Parts
	local secs = checkTime(t) // 1
	local z = Time.zone(zone)
	local days = secs // 86400
	local utcYear = civilFromDays(days)
	local tti, fold = fromUtc(z, secs, utcYear)
	local loc = secs + tti.utoff
	local ldays = loc // 86400
	local y, m, d = civilFromDays(ldays)
	if y < 1 or y > 9999 then
		fail("range", "Time is outside years 1 to 9999 in this zone")
	end
	local sod = loc - ldays * 86400
	local info = findTrans(z, loc, y, fold)
	return {
		year = y,
		month = m,
		day = d,
		hour = sod // 3600,
		minute = (sod // 60) % 60,
		second = sod % 60,
		weekday = weekdayOf(ldays),
		yearDay = yearDay(y, m, d),
		offset = info.utoff,
		dst = info.dst,
		abbreviation = info.abbr,
		fold = fold,
		zone = z.name,
	}
end

-- The UTC offset in seconds, whether daylight saving time is in effect, and the zone
-- abbreviation at time t in zone.
function Time.offset(t: number, zone: string?): (number, boolean, string)
	local p = Time.parts(t, zone)
	return p.offset, p.dst, p.abbreviation
end

local function whole(v: any, name: string, lo: number, hi: number): number
	if v == nil then
		return lo
	end
	v = Helpers.whole(v)
	if not v then
		fail("type", name .. " must be a whole number")
	end
	if v < lo or v > hi then
		fail("range", string.format("%s must be from %d to %d", name, lo, hi))
	end
	return v
end

-- local seconds since 1970 of a wall time, after range checks
local function wallSeconds(
	year: number,
	month: number,
	day: number,
	hour: number,
	minute: number,
	second: number
): number
	return daysFromCivil(year, month, day) * 86400 + hour * 3600 + minute * 60 + second
end

-- The time of a wall clock reading in zone. A reading that happens twice picks the first
-- unless fold is 1; one skipped by a forward change uses the offset from before it.
local function makeLocal(
	z: Zone,
	year: number,
	month: number,
	day: number,
	hour: number,
	minute: number,
	second: number,
	fold: number
): number
	local loc = wallSeconds(year, month, day, hour, minute, second)
	return loc - findTrans(z, loc, year, fold).utoff
end

export type MakeParts = {
	year: number,
	month: number?,
	day: number?,
	hour: number?,
	minute: number?,
	second: number?,
	fold: number?,
}

-- Builds a time from calendar parts in zone (default UTC). Missing parts are 1 for month
-- and day and 0 for the rest; second may have a fraction.
function Time.make(parts: MakeParts, zone: string?): number
	if type(parts) ~= "table" then
		fail("type", "Parts must be a table")
	end
	if parts.year == nil then
		fail("type", "Year is required")
	end
	local y = whole(parts.year, "Year", 1, 9999)
	local m = whole(parts.month or 1, "Month", 1, 12)
	local d = whole(parts.day or 1, "Day", 1, daysIn(y, m))
	local h = whole(parts.hour or 0, "Hour", 0, 23)
	local mi = whole(parts.minute or 0, "Minute", 0, 59)
	local sec: any = parts.second or 0
	if typeof(sec) == "integer" then
		sec = integer.tonumber(sec)
	end
	if type(sec) ~= "number" or sec ~= sec then
		fail("type", "Second must be a number")
	end
	if sec < 0 or sec >= 60 then
		fail("range", "Second must be from 0 to 59")
	end
	local fold = whole(parts.fold or 0, "Fold", 0, 1)
	local frac = sec - sec // 1
	local t = makeLocal(Time.zone(zone), y, m, d, h, mi, sec // 1, fold) + frac
	return checkTime(t)
end

--------------------------------------------------------------------------------
-- calendar arithmetic

export type Delta = {
	years: number?,
	months: number?,
	days: number?,
	hours: number?,
	minutes: number?,
	seconds: number?,
}

local MAX_MONTHS = 9999 * 12
local MAX_DAYS = 3652059

-- Adds calendar years, months and days to t's wall clock in zone (the day is clamped to
-- the end of a shorter month, and the wall time is kept, read with fold 0), then adds hours,
-- minutes and seconds as elapsed time.
function Time.add(t: number, delta: Delta, zone: string?): number
	t = checkTime(t)
	if type(delta) ~= "table" then
		fail("type", "Delta must be a table")
	end
	local years = whole(delta.years or 0, "Years", -9999, 9999)
	local months = whole(delta.months or 0, "Months", -MAX_MONTHS, MAX_MONTHS) + years * 12
	local days = whole(delta.days or 0, "Days", -MAX_DAYS, MAX_DAYS)
	local secs = 0
	for _, k in { { "hours", 3600 }, { "minutes", 60 }, { "seconds", 1 } } do
		local v: any = (delta :: any)[k[1]] or 0
		if typeof(v) == "integer" then
			v = integer.tonumber(v)
		end
		if type(v) ~= "number" or v ~= v or math.abs(v) > 1e12 then
			fail("type", "Delta " .. k[1] .. " must be a number")
		end
		secs += v * k[2]
	end
	local frac = t - t // 1
	local result = t
	if months ~= 0 or days ~= 0 then
		local p = Time.parts(t, zone)
		local mm = p.month - 1 + months
		local y = p.year + mm // 12
		local m = mm % 12 + 1
		if y < 1 or y > 9999 then
			fail("range", "The result is outside years 1 to 9999")
		end
		local d = math.min(p.day, daysIn(y, m))
		local dn = daysFromCivil(y, m, d) + days
		local y2, m2, d2 = civilFromDays(dn)
		if y2 < 1 or y2 > 9999 then
			fail("range", "The result is outside years 1 to 9999")
		end
		result = makeLocal(Time.zone(zone), y2, m2, d2, p.hour, p.minute, p.second, 0) + frac
	end
	return checkTime(result + secs, "The result")
end

--------------------------------------------------------------------------------
-- format: the base Format Date gate's placeholders

local DAY_NAMES = { "Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday" }
local MONTH_NAMES = {
	"January",
	"February",
	"March",
	"April",
	"May",
	"June",
	"July",
	"August",
	"September",
	"October",
	"November",
	"December",
}

Time.DAY_NAMES = DAY_NAMES
Time.MONTH_NAMES = MONTH_NAMES

local function formatParts(p: Parts, fmt: string): string
	local out = table.create(#fmt)
	local i, n = 1, #fmt
	while i <= n do
		local c = string.sub(fmt, i, i)
		if c ~= "%" then
			local j = string.find(fmt, "%", i, true) or n + 1
			table.insert(out, string.sub(fmt, i, j - 1))
			i = j
			continue
		end
		local k = string.sub(fmt, i + 1, i + 1)
		i += 2
		local h12 = if p.hour % 12 == 0 then 12 else p.hour % 12
		if k == "a" then
			table.insert(out, string.sub(DAY_NAMES[p.weekday + 1], 1, 3))
		elseif k == "A" then
			table.insert(out, DAY_NAMES[p.weekday + 1])
		elseif k == "w" then
			table.insert(out, tostring(p.weekday))
		elseif k == "y" then
			table.insert(out, string.format("%02d", p.year % 100))
		elseif k == "Y" then
			table.insert(out, string.format("%04d", p.year))
		elseif k == "b" then
			table.insert(out, string.sub(MONTH_NAMES[p.month], 1, 3))
		elseif k == "B" then
			table.insert(out, MONTH_NAMES[p.month])
		elseif k == "m" then
			table.insert(out, string.format("%02d", p.month))
		elseif k == "d" then
			table.insert(out, string.format("%02d", p.day))
		elseif k == "e" then
			table.insert(out, tostring(p.day))
		elseif k == "j" then
			table.insert(out, string.format("%03d", p.yearDay))
		elseif k == "l" then
			table.insert(out, tostring(h12))
		elseif k == "I" then
			table.insert(out, string.format("%02d", h12))
		elseif k == "H" then
			table.insert(out, string.format("%02d", p.hour))
		elseif k == "M" then
			table.insert(out, string.format("%02d", p.minute))
		elseif k == "S" then
			table.insert(out, string.format("%02d", p.second))
		elseif k == "p" then
			table.insert(out, if p.hour < 12 then "AM" else "PM")
		elseif k == "P" then
			table.insert(out, if p.hour < 12 then "am" else "pm")
		else
			-- "%%" is "%", any other letter stands for itself, and a lone "%" at the end
			-- gives nothing
			table.insert(out, k)
		end
	end
	return table.concat(out)
end

Time.DEFAULT_FORMAT = "%Y-%m-%d %H:%M:%S"

-- Formats time t in zone with the base Format Date gate's placeholders.
function Time.format(t: number, fmt: string?, zone: string?): string
	local f = fmt or Time.DEFAULT_FORMAT
	if type(f) ~= "string" then
		fail("type", "Format must be a string")
	end
	if #f > MAX_FORMAT then
		fail("limit", "Format is longer than 4,096 bytes")
	end
	return formatParts(Time.parts(t, zone), f)
end

--------------------------------------------------------------------------------
-- ISO 8601

local function offsetText(off: number, utc: boolean): string
	if off == 0 and utc then
		return "Z"
	end
	local sign = if off < 0 then "-" else "+"
	local a = math.abs(off)
	local h, m, s = a // 3600, (a // 60) % 60, a % 60
	if s ~= 0 then
		return string.format("%s%02d:%02d:%02d", sign, h, m, s)
	end
	return string.format("%s%02d:%02d", sign, h, m)
end

-- Writes t as ISO 8601 in zone: "2027-01-15T08:00:00Z" in UTC, else with the zone's
-- offset ("2027-01-15T03:00:00-05:00"). digits (0 to 6) adds that many fraction digits.
function Time.iso(t: number, zone: string?, digits: number?): string
	local p = Time.parts(t, zone)
	local n = whole(digits or 0, "Digits", 0, 6)
	local frac = ""
	if n > 0 then
		-- The fraction, cut to n digits. A number such as 0.123 is stored as a binary value just
		-- under it, so the cut is taken half a unit of t's precision up: text Time.parse read
		-- writes back the same, as long as t holds that many digits.
		local tt = checkTime(t)
		local _, e = math.frexp(tt)
		local scale = 10 ^ n
		local f = math.min((tt - tt // 1 + 2 ^ (e - 54)) * scale // 1, scale - 1)
		frac = "." .. string.format("%0" .. n .. "d", f)
	end
	return string.format(
		"%04d-%02d-%02dT%02d:%02d:%02d%s%s",
		p.year,
		p.month,
		p.day,
		p.hour,
		p.minute,
		p.second,
		frac,
		offsetText(p.offset, p.zone == "UTC" or p.zone == "Etc/UTC")
	)
end

-- ISO week date to days since 1970 (Monday of week 1 is the Monday on or before Jan 4)
local function isoWeekDays(y: number, w: number, d: number): number?
	local jan4 = daysFromCivil(y, 1, 4)
	local wd = (weekdayOf(jan4) + 6) % 7 -- 0 = Monday
	local week1 = jan4 - wd
	if w == 53 then
		local jan1 = (weekdayOf(daysFromCivil(y, 1, 1)) + 6) % 7
		if not (jan1 == 3 or (jan1 == 2 and isLeap(y))) then
			return nil
		end
	end
	return week1 + (w - 1) * 7 + (d - 1)
end

type Parsed = {
	days: number,
	secs: number,
	micro: number,
	offset: number?,
}

local function syntax(text: string): never
	fail("syntax", 'Not an ISO 8601 date: "' .. text .. '"')
end

-- Parses the strict profile; returns nil for text outside it.
local function parseIso(text: string): Parsed
	local n = #text
	local y, i, extended, days
	local ys, rest = string.match(text, "^(%d%d%d%d)()")
	if not ys then
		syntax(text)
	end
	y = tonumber(ys) :: number
	i = rest :: number
	if y < 1 then
		fail("range", "Year must be from 1 to 9999")
	end
	local function ymd(m: number, d: number): number
		if m < 1 or m > 12 then
			fail("range", "Month must be from 1 to 12")
		end
		if d < 1 or d > daysIn(y, m) then
			fail("range", string.format("Day must be from 1 to %d", daysIn(y, m)))
		end
		return daysFromCivil(y, m, d)
	end
	local function week(w: number, d: number): number
		if w < 1 or w > 53 or d < 1 or d > 7 then
			fail("range", "Week must be from 1 to 53 and its day from 1 to 7")
		end
		local v = isoWeekDays(y, w, d)
		if not v then
			fail("range", string.format("%d has no week 53", y))
		end
		return v
	end
	local m, d, w, r
	m, d, r = string.match(text, "^%-(%d%d)%-(%d%d)()", i)
	if m then
		extended, days, i = true, ymd(tonumber(m) :: number, tonumber(d) :: number), r
	else
		w, d, r = string.match(text, "^%-W(%d%d)%-(%d)()", i)
		if w then
			extended, days, i = true, week(tonumber(w) :: number, tonumber(d) :: number), r
		else
			w, r = string.match(text, "^%-W(%d%d)()", i)
			if w then
				extended, days, i = true, week(tonumber(w) :: number, 1), r
			else
				m, d, r = string.match(text, "^(%d%d)(%d%d)()", i)
				if m then
					extended, days, i = false, ymd(tonumber(m) :: number, tonumber(d) :: number), r
				else
					w, d, r = string.match(text, "^W(%d%d)(%d)()", i)
					if w then
						extended, days, i =
							false, week(tonumber(w) :: number, tonumber(d) :: number), r
					else
						w, r = string.match(text, "^W(%d%d)()", i)
						if w then
							extended, days, i = false, week(tonumber(w) :: number, 1), r
						else
							syntax(text)
						end
					end
				end
			end
		end
	end
	i = i :: number
	local out: Parsed = { days = days :: number, secs = 0, micro = 0, offset = nil }
	if i > n then
		return out
	end
	local sep = string.sub(text, i, i)
	if sep ~= "T" and sep ~= "t" and sep ~= " " then
		syntax(text)
	end
	i += 1
	local hh, mm, ss
	hh, r = string.match(text, "^(%d%d)()", i)
	if not hh then
		syntax(text)
	end
	i = r :: number
	local colon = if extended then ":" else ""
	mm, r = string.match(text, "^" .. colon .. "(%d%d)()", i)
	if mm then
		i = r :: number
		ss, r = string.match(text, "^" .. colon .. "(%d%d)()", i)
		if ss then
			i = r :: number
			local f
			f, r = string.match(text, "^[.,](%d+)()", i)
			if f then
				if #f > 9 then
					fail("syntax", "Fractions of a second have at most 9 digits")
				end
				i = r :: number
				out.micro = tonumber(string.sub(f .. "00000", 1, 6)) :: number
			end
		end
	end
	local H, M, S = tonumber(hh) :: number, tonumber(mm) or 0, tonumber(ss) or 0
	if H > 23 then
		fail("range", "Hour must be from 0 to 23")
	end
	if M > 59 then
		fail("range", "Minute must be from 0 to 59")
	end
	if S > 59 then
		fail("range", "Second must be from 0 to 59")
	end
	out.secs = H * 3600 + M * 60 + S
	if i > n then
		return out
	end
	local c = string.sub(text, i, i)
	if c == "Z" and i == n then
		out.offset = 0
		return out
	end
	if c ~= "+" and c ~= "-" then
		syntax(text)
	end
	local oh, om
	oh, om, r = string.match(text, "^[+-](%d%d):?(%d%d)()", i)
	if not oh then
		oh, r = string.match(text, "^[+-](%d%d)()", i)
		om = "00"
	end
	if not oh or r ~= n + 1 then
		syntax(text)
	end
	local ohn, omn = tonumber(oh) :: number, tonumber(om) :: number
	if ohn > 23 or omn > 59 then
		fail("range", "Offset must be under 24 hours, with minutes from 0 to 59")
	end
	out.offset = (ohn * 3600 + omn * 60) * (if c == "-" then -1 else 1)
	return out
end

-- Parses ISO 8601 text into whole seconds, microseconds and the offset used; for tests.
function Time._parse(text: string, zone: string?): (number, number, number)
	if type(text) ~= "string" then
		fail("type", "Text must be a string")
	end
	if #text > MAX_TEXT then
		fail("limit", "Text is longer than 256 bytes")
	end
	local p = parseIso(text)
	local loc = p.days * 86400 + p.secs
	local t, off
	if p.offset then
		off = p.offset :: number
		t = loc - off
	else
		local z = Time.zone(zone)
		local y = civilFromDays(p.days)
		off = findTrans(z, loc, y, 0).utoff
		t = loc - off
	end
	if t < Time.MIN or t > Time.MAX then
		fail("range", "The time is outside years 1 to 9999 in UTC")
	end
	return t, p.micro, off
end

-- Parses ISO 8601 text: a date (2027-01-15, 20270115, 2027-W02-5, 2027-W02), optionally
-- T or a space and a time (09, 09:30, 09:30:15, 09:30:15.250), then Z or an offset
-- (+05:30, -0800, +09). Text without an offset is read in zone (default UTC). Returns the
-- time (fractions kept to the microsecond) and the offset that applied.
function Time.parse(text: string, zone: string?): (number, number)
	local t, micro, off = Time._parse(text, zone)
	return t + micro / 1e6, off
end

--------------------------------------------------------------------------------
-- internals for the cron module

Time._fromUtc = fromUtc
Time._findTrans = findTrans
Time._weekdayOf = weekdayOf
Time._daysIn = daysIn

return Time
