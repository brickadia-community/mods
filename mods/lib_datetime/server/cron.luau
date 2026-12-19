--!strict
-- Cron schedules: the classic five fields (minute, hour, day of month, month, day of
-- week), with an optional seconds field in front of them, and the next time a schedule
-- fires, in any zone. The dialect and its results match croniter (with seconds first, as
-- its second_at_beginning option reads them; see tests/): names, ranges (a reversed range
-- wraps), steps, lists, ?, L, nW,
-- d#n, Ld and the @hourly ... @yearly macros, with day of month and day of week OR-ed when
-- both are restricted. A wall time skipped by a clock change fires at the end of the gap
-- unless the hour field is *, and a time that happens twice fires at both instants.
--
-- server/cron.luau follows croniter's field expansion and its search for the next time
-- (_calc and _add_tzinfo). croniter is at
-- https://github.com/pallets-eco/croniter and is under this license:
--
-- Copyright (C) 2010-2012 Matsumoto Taichi
--
-- Permission is hereby granted, free of charge, to any person obtaining a copy of this
-- software and associated documentation files (the "Software"), to deal in the Software
-- without restriction, including without limitation the rights to use, copy, modify, merge,
-- publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons
-- to whom the Software is furnished to do so, subject to the following conditions:
--
-- The above copyright notice and this permission notice shall be included in all copies or
-- substantial portions of the Software.
--
-- THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED,
-- INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR
-- PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE
-- FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR
-- OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER
-- DEALINGS IN THE SOFTWARE.

local Helpers = require("@lib_helpers/server/api")
local Time = require("./time")

local Cron = {}

local fail = Time.fail

local MAX_EXPRESSION = 256
local MAX_FIELD = 256
local MAX_YEARS = 50
-- search steps per Cron.next (about 0.6 microseconds each); schedules that can fire need
-- a few hundred at most, and those that never can are caught at parse
local MAX_STEPS = 2000

-- a schedule's fields by index; SECOND is set only for an expression with six fields
local MINUTE, HOUR, DAY, MONTH, DOW, SECOND = 1, 2, 3, 4, 5, 6
local RANGES = { { 0, 59 }, { 0, 23 }, { 1, 31 }, { 1, 12 }, { 0, 6 }, { 0, 59 } }
local LEN_MEANS_ALL = { 60, 24, 31, 12, 7, 60 }
local FIELD_NAMES = { "Minute", "Hour", "Day Of Month", "Month", "Day Of Week", "Second" }

local MONTHS: { [string]: number } = {
	jan = 1,
	feb = 2,
	mar = 3,
	apr = 4,
	may = 5,
	jun = 6,
	jul = 7,
	aug = 8,
	sep = 9,
	oct = 10,
	nov = 11,
	dec = 12,
}
local DAYS: { [string]: number } = { sun = 0, mon = 1, tue = 2, wed = 3, thu = 4, fri = 5, sat = 6 }
local ALPHA: { { [string]: any } } = { {}, {}, { l = "l" }, MONTHS, DAYS, {} }

local ALIASES: { [string]: string } = {
	["@midnight"] = "0 0 * * *",
	["@hourly"] = "0 * * * *",
	["@daily"] = "0 0 * * *",
	["@weekly"] = "0 0 * * 0",
	["@monthly"] = "0 0 1 * *",
	["@yearly"] = "0 0 1 1 *",
	["@annually"] = "0 0 1 1 *",
}

export type Field = {
	star: boolean,
	list: { number },
	last: boolean,
}

export type Schedule = {
	expression: string,
	-- minute, hour, day of month, month, day of week, and second when the expression has six
	fields: { Field },
	-- true for six fields: the schedule fires on whole seconds instead of whole minutes
	seconds: boolean,
	-- weekday -> { n = true } where n is 1 to 5, or 0 for "last"
	nth: { [number]: { [number]: boolean } }?,
	-- days of month with W (nearest weekday)
	nearest: { number }?,
	-- true when no day of any month the schedule allows can match it, so it never fires
	never: boolean?,
}

-- s without leading and trailing white space, in time linear in #s
local trim = Helpers.trim

local function bad(expr: string, why: string): never
	fail("syntax", 'Bad cron expression "' .. expr .. '": ' .. why)
end

local function isDigits(s: string): boolean
	return s ~= "" and string.find(s, "^%d+$") ~= nil
end

-- v for a message, or text (the digits v was read from) when v is too large to print whole
local function shown(v: number, text: any): string
	if math.abs(v) < 1e15 then
		return string.format("%d", v)
	end
	return tostring(text)
end

local function alias(v: number, field: number): number
	if field == DOW and v == 7 then
		return 0
	end
	return v
end

local function alphaconv(expr: string, field: number, key: string): any
	local v = ALPHA[field][key]
	if v == nil then
		bad(expr, "unknown value " .. key .. " in " .. FIELD_NAMES[field])
	end
	return v
end

local WEEKDAY_NAMES = "sun|mon|tue|wed|thu|fri|sat"

-- the "he" part of croniter's day-of-week nth pattern: a weekday, weekday range, month,
-- month range, number, number range, or a word
local function nthHead(s: string): boolean
	if string.find(s, "^%w+$") then
		return true
	end
	if string.find(s, "^%d+%-%d+$") then
		return true
	end
	local a, b = string.match(s, "^(%a%a%a)%-(%a%a%a)$")
	if a then
		local both = (
			string.find(WEEKDAY_NAMES, a, 1, true)
			and string.find(WEEKDAY_NAMES, b :: string, 1, true)
		) or (MONTHS[a] and MONTHS[b :: string])
		return both ~= nil and both ~= false
	end
	return false
end

-- Expands one field the way croniter does; returns its values (numbers, "*" or "l") and
-- fills nth, literals and nearest.
local function expandField(
	expr: string,
	field: number,
	text: string,
	otherDayText: string,
	nth: { [number]: { [any]: boolean } },
	literals: { [number]: boolean },
	nearest: { number }
): { any }
	local fmin, fmax = RANGES[field][1], RANGES[field][2]
	if string.find(text, "?", 1, true) then
		if text ~= "?" then
			bad(expr, "? can't be used with other characters")
		end
		if field ~= DAY and field ~= DOW then
			bad(expr, "? is only for Day Of Month and Day Of Week")
		end
		text = "*"
	end
	local work: { any } = string.split(text, ",")
	local res: { any } = {}
	local seen: { [any]: boolean } = {}
	local count = 0
	while #work > 0 do
		count += 1
		if count > 1000 then
			bad(expr, "too many values")
		end
		local e: any = table.remove(work)
		local nthOf: any = nil
		if type(e) == "number" or isDigits(e) then
			local t = alias(tonumber(e) :: number, field)
			if t < fmin or t > fmax then
				bad(
					expr,
					string.format(
						"%s %s is outside %d to %d",
						FIELD_NAMES[field],
						shown(t, e),
						fmin,
						fmax
					)
				)
			end
			table.insert(res, t)
			if field == DOW then
				literals[t] = true
			end
			continue
		end
		if e == "*" then
			table.insert(res, "*")
			continue
		end
		if field == DOW then
			local head, last = string.match(e, "^(.+)#(%d+)$")
			if head and nthHead(head) then
				e = head
				nthOf = tonumber(last)
				if nthOf < 1 or nthOf > 5 then
					bad(expr, "# takes 1 to 5")
				end
			else
				local d = string.match(e, "^l(%d+)$")
				if d then
					e = d
					nthOf = "l"
				end
			end
		end
		if field == DAY then
			local w = string.match(e, "^(%d+)w$") or string.match(e, "^w(%d+)$")
			if w then
				local wd = tonumber(w) :: number
				if wd < 1 or wd > 31 then
					bad(expr, "W takes a day from 1 to 31")
				end
				if #work > 0 or #res > 0 then
					bad(expr, "W can only be used with a single day")
				end
				table.insert(nearest, wd)
				table.insert(res, wd)
				continue
			end
		end
		local t: string = e
		local rest = string.match(t, "^%*(/.+)$")
		if rest then
			t = fmin .. "-" .. fmax .. rest
		end
		local low, high, step = string.match(t, "^([^-]+)-([^-/]+)/(%d+)$")
		if not low then
			low, high = string.match(t, "^([^-]+)-([^-/]+)$")
			step = nil
		end
		local startWithStep = false
		if not low then
			local a, b = string.match(t, "^(.+)/(.+)$")
			if a then
				t = a .. "-" .. fmax .. "/" .. b
				low, high, step = string.match(t, "^([^-]+)-([^-/]+)/(%d+)$")
				if not low then
					low, high = string.match(t, "^([^-]+)-([^-/]+)$")
					step = nil
				end
				startWithStep = low ~= nil
			end
		end
		if low then
			local highIsLastDay = field == DAY and high == "l"
			if highIsLastDay then
				high = "31"
			end
			if not isDigits(low) then
				low = tostring(alphaconv(expr, field, low))
			end
			if not isDigits(high :: string) then
				high = tostring(alphaconv(expr, field, high :: string))
			end
			local st = if step then tonumber(step) :: number else 1
			if st == 0 then
				bad(expr, "a step can't be 0")
			end
			if not isDigits(low) or not isDigits(high :: string) then
				bad(expr, "bad range " .. tostring(low) .. "-" .. tostring(high))
			end
			local lo, hi =
				alias(tonumber(low) :: number, field), alias(tonumber(high) :: number, field)
			if math.min(lo, hi) < fmin or math.max(lo, hi) > fmax then
				bad(
					expr,
					string.format("range outside %d to %d in %s", fmin, fmax, FIELD_NAMES[field])
				)
			end
			local atMax = (startWithStep or highIsLastDay) and lo == hi
			if lo == hi and not startWithStep and not highIsLastDay then
				lo, hi = fmin, fmax
			end
			local rng = {}
			if atMax then
				rng = { lo }
			elseif lo > hi then
				for v = lo, fmax, st do
					table.insert(rng, v)
				end
				local skip = 0
				if #rng > 0 then
					local lastV = rng[#rng]
					local already = fmax - lastV
					local curpos = lastV - fmin
					if curpos + st > fmax - fmin + 1 and already < st then
						skip = st - already - 1
					end
				end
				for v = fmin + skip, hi, st do
					table.insert(rng, v)
				end
			else
				for v = lo, hi, st do
					table.insert(rng, v)
				end
			end
			for _, v in rng do
				local item: any = v
				if field == DOW and nthOf and nthOf ~= "l" then
					item = v .. "#" .. nthOf
				end
				if not seen[item] then
					table.insert(work, item)
				end
			end
			for _, v in rng do
				local item: any = v
				if field == DOW and nthOf and nthOf ~= "l" then
					item = v .. "#" .. nthOf
				end
				seen[item] = true
			end
		else
			if string.sub(t, 1, 1) == "-" then
				bad(expr, "negative numbers are not allowed")
			end
			local v: any = t
			if not (isDigits(t) or t == "*") then
				v = alphaconv(expr, field, t)
			end
			if type(v) == "string" and isDigits(v) then
				v = tonumber(v)
			end
			if type(v) == "number" then
				v = alias(v, field)
				if v < fmin or v > fmax then
					bad(
						expr,
						string.format(
							"%s %s is outside %d to %d",
							FIELD_NAMES[field],
							shown(v, t),
							fmin,
							fmax
						)
					)
				end
			end
			table.insert(res, v)
			if field == DOW and nthOf then
				local key = v :: number
				nth[key] = nth[key] or {}
				nth[key][nthOf] = true
			elseif field == DOW and v ~= "*" then
				literals[v :: number] = true
			end
		end
	end
	-- unique, sorted the way croniter sorts ("*" first, numbers, then "l")
	local uniq: { [any]: boolean } = {}
	local out: { any } = {}
	for _, v in res do
		if not uniq[v] then
			uniq[v] = true
			table.insert(out, v)
		end
	end
	table.sort(out, function(a: any, b: any): boolean
		local ka = if type(a) == "number" then string.format("%02d", a) else a
		local kb = if type(b) == "number" then string.format("%02d", b) else b
		return ka < kb
	end)
	if #out == LEN_MEANS_ALL[field] and not uniq["l"] then
		if
			not ((field == DAY and otherDayText ~= "*") or (field == DOW and otherDayText ~= "*"))
		then
			out = { "*" }
		end
	end
	return out
end

-- the lengths each month can have
local MONTH_DAYS = {
	{ 31 },
	{ 28, 29 },
	{ 31 },
	{ 30 },
	{ 31 },
	{ 30 },
	{ 31 },
	{ 31 },
	{ 30 },
	{ 31 },
	{ 30 },
	{ 31 },
}

-- Whether some day of some allowed month meets the day of month (or W) and the day of
-- week together: a W day is a weekday, and a # or L day lies in its week of the month.
-- When it is false the schedule never fires, which a search would only find out after
-- 50 years of months.
local function canFire(
	fields: { Field },
	nth: { [number]: { [number]: boolean } }?,
	nearest: { number }?
): boolean
	local dom, months = fields[DAY], fields[MONTH]
	if not nth and not nearest and (dom.star or not fields[DOW].star) then
		-- no day of month, or days of month OR-ed with days of week
		return true
	end
	if nearest then
		-- a W day is always a Monday to Friday
		local weekday = fields[DOW].star and not nth
		for wd in nth or {} do
			weekday = weekday or (wd >= 1 and wd <= 5)
		end
		if not nth then
			for _, wd in fields[DOW].list do
				weekday = weekday or (wd >= 1 and wd <= 5)
			end
		end
		if not weekday then
			return false
		end
	end
	-- whether day d of a month of len days is the nth weekday of its kind for some # or L
	local function nthOk(d: number, len: number): boolean
		if not nth then
			return true
		end
		for _, ns in nth do
			for n in ns do
				if n == 0 then
					if d > len - 7 then
						return true
					end
				elseif d > 7 * (n - 1) and d <= 7 * n then
					return true
				end
			end
		end
		return false
	end
	for m = 1, 12 do
		if months.star or table.find(months.list, m) then
			for _, len in MONTH_DAYS[m] do
				if nearest then
					for _, w in nearest do
						-- the nearest weekday is a day either side of the (clamped) day, or two
						-- days in from the first or last day of the month
						local c = math.min(w, len)
						local lo = if c == len then len - 2 else math.max(1, c - 1)
						local hi = if c == 1 then 3 else math.min(len, c + 1)
						for d = lo, hi do
							if nthOk(d, len) then
								return true
							end
						end
					end
				elseif dom.star then
					for d = 1, len do
						if nthOk(d, len) then
							return true
						end
					end
				else
					if dom.last and nthOk(len, len) then
						return true
					end
					for _, d in dom.list do
						if d <= len and nthOk(d, len) then
							return true
						end
					end
				end
			end
		end
	end
	return false
end

-- parsed schedules by their expression, at most 512: a plain table, as a lookup here costs
-- less than a call into a shared cache
local cache: { [string]: Schedule } = {}
local cacheCount = 0
local CACHE_LIMIT = 512

-- Parses a cron expression (cached). Raises a "syntax" error for a bad one.
function Cron.parse(expression: string): Schedule
	if type(expression) ~= "string" then
		fail("type", "Expression must be a string")
	end
	local hit = cache[expression]
	if hit then
		return hit
	end
	if #expression > MAX_EXPRESSION then
		fail("limit", "Expression is longer than 256 bytes")
	end
	local efl = string.lower(expression)
	efl = ALIASES[efl] or efl
	local parts = {}
	for w in string.gmatch(efl, "[^ \t\n\r\f\v]+") do
		table.insert(parts, w)
	end
	if #parts == 7 then
		bad(expression, "a year field is not supported; use 5 fields, or 6 with second first")
	end
	if #parts ~= 5 and #parts ~= 6 then
		bad(
			expression,
			"use 5 fields: minute, hour, day of month, "
				.. "month and day of week, or 6 with second first"
		)
	end
	local seconds = #parts == 6
	if seconds then
		-- seconds come first in the text and last in fields
		table.insert(parts, table.remove(parts, 1) :: string)
	end
	local nth: { [number]: { [any]: boolean } } = {}
	local literals: { [number]: boolean } = {}
	local nearest: { number } = {}
	local fields: { Field } = {}
	for i = 1, #parts do
		local other = if i == DAY then parts[DOW] elseif i == DOW then parts[DAY] else ""
		local vals = expandField(expression, i, parts[i], other, nth, literals, nearest)
		local f: Field = { star = false, list = {}, last = false }
		for _, v in vals do
			if v == "*" then
				f.star = true
			elseif v == "l" then
				f.last = true
			else
				table.insert(f.list, v)
			end
		end
		fields[i] = f
	end
	local hasNth = next(nth) ~= nil
	if hasNth then
		local dowSet: { [any]: boolean } = {}
		for _, v in fields[DOW].list do
			if not nth[v] then
				dowSet[v] = true
			end
		end
		local literalCount = 0
		for _ in literals do
			literalCount += 1
		end
		if literalCount ~= 7 then
			for v in literals do
				if nth[v] then
					dowSet[v] = true
				end
			end
		end
		local distinct = #fields[DOW].list + (if fields[DOW].star then 1 else 0)
		if next(dowSet) ~= nil and distinct ~= 7 then
			bad(expression, "Day Of Week can't mix plain days with # or L")
		end
	end
	local nthOut: { [number]: { [number]: boolean } }? = nil
	if hasNth then
		local o: { [number]: { [number]: boolean } } = {}
		for wd, ns in nth do
			o[wd] = {}
			for n in ns do
				o[wd][if n == "l" then 0 else n] = true
			end
		end
		nthOut = o
	end
	local s: Schedule = {
		expression = expression,
		fields = fields,
		seconds = seconds,
		nth = nthOut,
		nearest = if #nearest > 0 then nearest else nil,
	}
	if not canFire(fields, s.nth, s.nearest) then
		s.never = true
	end
	if cacheCount >= CACHE_LIMIT then
		cache, cacheCount = {}, 0
	end
	cache[expression] = s
	cacheCount += 1
	return s
end

-- Whether a cron expression is valid, and the reason when it isn't.
function Cron.check(expression: string): (boolean, string?)
	local ok, err = pcall(Cron.parse, expression)
	if ok then
		return true, nil
	end
	return false, tostring((err :: any).message or err)
end

-- Joins the field texts into one expression, after checking that none holds a space or is
-- longer than MAX_FIELD bytes, and that the expression is at most MAX_EXPRESSION bytes. An
-- empty or missing field is "*", except second: a missing, empty or 0 second leaves the
-- expression at five fields (which fire at second 0), and any other second goes first.
function Cron.fromFields(
	minute: string?,
	hour: string?,
	dayOfMonth: string?,
	month: string?,
	dayOfWeek: string?,
	second: string?
): string
	local list: { any } =
		{ minute or "", hour or "", dayOfMonth or "", month or "", dayOfWeek or "", second or "" }
	for i, v in list do
		if type(v) ~= "string" then
			fail("type", FIELD_NAMES[i] .. " must be a string")
		end
		if #v > MAX_FIELD then
			fail("limit", FIELD_NAMES[i] .. " is longer than 256 bytes")
		end
		v = trim(v)
		if v == "" and i ~= SECOND then
			v = "*"
		end
		if string.find(v, "%s") then
			fail("syntax", FIELD_NAMES[i] .. ' holds a space: "' .. v .. '"')
		end
		list[i] = v
	end
	local sec = table.remove(list) :: string
	if sec ~= "" and sec ~= "0" then
		table.insert(list, 1, sec)
	end
	local expression = table.concat(list, " ")
	if #expression > MAX_EXPRESSION then
		fail(
			"limit",
			(if #list == 6 then "The six" else "The five")
				.. " fields together are longer than 256 bytes"
		)
	end
	return expression
end

--------------------------------------------------------------------------------
-- search: croniter's _calc, on local seconds ("wall" times without a zone)

type Aware = { wall: number, fold: number }

local civil = Time._civilFromDays
local fromCivil = Time._daysFromCivil
local daysIn = Time._daysIn
local findTrans = Time._findTrans
local fromUtc = Time._fromUtc
local weekdayOf = Time._weekdayOf

local BadDate = {}

local function noMatch(): never
	error(BadDate, 0)
end

local function fieldsOf(w: number): (number, number, number, number, number, number)
	local days = w // 86400
	local y, m, d = civil(days)
	local sod = w - days * 86400
	return y, m, d, sod // 3600, (sod // 60) % 60, sod % 60
end

local function mk(y: number, m: number, d: number, h: number, mi: number): number
	if y < 1 or y > 9999 then
		noMatch()
	end
	return fromCivil(y, m, d) * 86400 + h * 3600 + mi * 60
end

local function nearestDiff(x: number, f: Field, rangeVal: number): number
	for _, d in f.list do
		if d <= rangeVal and d >= x then
			return d - x
		end
	end
	if f.last and rangeVal >= x then
		return rangeVal - x
	end
	local first = f.list[1]
	return first - x + rangeVal
end

-- days of month y-m that fall on weekday wd (0 = Sunday)
local function nthDays(y: number, m: number, wd: number): { number }
	local first = 1 + (wd - weekdayOf(fromCivil(y, m, 1))) % 7
	local out = {}
	for d = first, daysIn(y, m), 7 do
		table.insert(out, d)
	end
	return out
end

local function nearestWeekday(y: number, m: number, day: number): number
	local last = daysIn(y, m)
	day = math.min(day, last)
	local wd = weekdayOf(fromCivil(y, m, day))
	if wd >= 1 and wd <= 5 then
		return day
	end
	if wd == 6 then
		return if day > 1 then day - 1 else day + 2
	end
	return if day < last then day + 1 else day - 2
end

type Ctx = { steps: number }

-- the next matching wall minute (wall second, for six fields) after `now` (a wall time),
-- searching up to 50 years
local function calcNaive(s: Schedule, now: number, fields: { Field }, ctx: Ctx): number
	local secs = fields[SECOND]
	local w = if secs then now // 1 + 1 else (now + 60) // 60 * 60
	local y0 = civil(w // 86400)
	local year = y0
	local minutes, hours, dom, months, dow =
		fields[MINUTE], fields[HOUR], fields[DAY], fields[MONTH], fields[DOW]
	local nth, nearest = s.nth, s.nearest
	while math.abs(year - y0) <= MAX_YEARS do
		ctx.steps += 1
		if ctx.steps > MAX_STEPS then
			fail("limit", "The schedule took too long to search")
		end
		local y, m, d, h, mi, sec = fieldsOf(w)
		year = y
		-- month
		if not months.star then
			local diff = nearestDiff(m, months, 12)
			if diff ~= 0 then
				local mm = m - 1 + diff
				w = mk(y + mm // 12, mm % 12 + 1, 1, 0, 0)
				year = civil(w // 86400)
				continue
			end
		end
		-- day of month
		if nearest then
			local cands = {}
			for _, wday in nearest do
				local c = nearestWeekday(y, m, wday)
				if d <= c then
					table.insert(cands, c)
				end
			end
			if #cands == 0 then
				w = (w // 86400 + (daysIn(y, m) - d + 1)) * 86400
				if civil(w // 86400) > 9999 then
					noMatch()
				end
				year = civil(w // 86400)
				continue
			end
			table.sort(cands)
			local diff = cands[1] - d
			if diff ~= 0 then
				w = (w // 86400 + diff) * 86400
				year = civil(w // 86400)
				continue
			end
		elseif not dom.star then
			local days = daysIn(y, m)
			if not (dom.last and days == d) then
				local diff = nearestDiff(d, dom, days)
				if diff ~= 0 then
					w = (w // 86400 + diff) * 86400
					if civil(w // 86400) > 9999 then
						noMatch()
					end
					year = civil(w // 86400)
					continue
				end
			end
		end
		-- day of week
		if nth then
			local cands = {}
			for wd, ns in nth do
				local c = nthDays(y, m, wd)
				for n in ns do
					local cand = nil
					if n == 0 then
						cand = c[#c]
					elseif #c >= n then
						cand = c[n]
					end
					if cand and d <= cand then
						table.insert(cands, cand)
					end
				end
			end
			if #cands == 0 then
				w = (w // 86400 + (daysIn(y, m) - d + 1)) * 86400
				if civil(w // 86400) > 9999 then
					noMatch()
				end
				year = civil(w // 86400)
				continue
			end
			table.sort(cands)
			local diff = cands[1] - d
			if diff ~= 0 then
				w = (w // 86400 + diff) * 86400
				year = civil(w // 86400)
				continue
			end
		elseif not dow.star then
			local diff = nearestDiff(weekdayOf(w // 86400), dow, 7)
			if diff ~= 0 then
				w = (w // 86400 + diff) * 86400
				if civil(w // 86400) > 9999 then
					noMatch()
				end
				year = civil(w // 86400)
				continue
			end
		end
		-- hour
		if not hours.star then
			local diff = nearestDiff(h, hours, 24)
			if diff ~= 0 then
				w = (w // 3600 + diff) * 3600
				year = civil(w // 86400)
				continue
			end
		end
		-- minute
		if not minutes.star then
			local diff = nearestDiff(mi, minutes, 60)
			if diff ~= 0 then
				w = (w // 60 + diff) * 60
				year = civil(w // 86400)
				continue
			end
		end
		-- second
		if secs and not secs.star then
			local diff = nearestDiff(sec, secs, 60)
			if diff ~= 0 then
				w += diff
				year = civil(w // 86400)
				continue
			end
		end
		return w
	end
	noMatch()
	error("unreachable")
end

-- the UTC offset of an aware wall time (zoneinfo's utcoffset)
local function offsetOf(z: Time.Zone, a: Aware): number
	return findTrans(z, a.wall, civil(a.wall // 86400), a.fold).utoff
end

local function instant(z: Time.Zone, a: Aware): number
	return a.wall - offsetOf(z, a)
end

-- the aware wall time at UTC instant ts (zoneinfo's fromutc)
local function fromInstant(z: Time.Zone, ts: number): Aware
	local tti, fold = fromUtc(z, ts, civil(ts // 86400))
	return { wall = ts + tti.utoff, fold = fold }
end

local function exists(z: Time.Zone, a: Aware): boolean
	return fromInstant(z, instant(z, a)).wall == a.wall
end

-- croniter's _add_tzinfo for a forward search
local function addZone(z: Time.Zone, w: number, now: Aware): (Aware, boolean)
	local result: Aware = { wall = w, fold = 0 }
	if not exists(z, result) then
		local n = 0
		while not exists(z, result) do
			n += 1
			if n > 2000 then
				fail("limit", "A clock change in this zone is too long to search past")
			end
			result = { wall = result.wall + 60, fold = 0 }
		end
		return result, false
	end
	local farther: Aware = { wall = w, fold = 1 }
	if offsetOf(z, result) ~= offsetOf(z, farther) then
		if not (instant(z, result) > instant(z, now)) then
			result = farther
		end
	end
	return result, true
end

-- The first wall time that exists after skipped wall time w, when stepping from w a minute
-- at a time first reached `after`, a wall time that exists.
local function gapEnd(z: Time.Zone, w: number, after: number): number
	local lo, hi = math.max(w, after - 60), after
	while hi - lo > 1 do
		local mid = (lo + hi) // 2
		if exists(z, { wall = mid, fold = 0 }) then
			hi = mid
		else
			lo = mid
		end
	end
	return hi
end

local function calcAware(s: Schedule, z: Time.Zone, now: Aware, fields: { Field }, ctx: Ctx): Aware
	local w = calcNaive(s, now.wall, fields, ctx)
	local hoursStar = fields[HOUR].star
	local aware, ok = addZone(z, w, now)
	if not ok and (not (instant(z, aware) > instant(z, now)) or hoursStar) then
		while not ok do
			if fields[SECOND] then
				-- every match inside the gap is skipped too: go to the first one after it,
				-- which a second at a time could take thousands of steps to reach
				w = calcNaive(s, gapEnd(z, w, aware.wall) - 1, fields, ctx)
			else
				w = calcNaive(s, w, fields, ctx)
			end
			aware, ok = addZone(z, w, now)
		end
	end
	local delta = offsetOf(z, aware) - offsetOf(z, now)
	if delta == 0 then
		return aware
	end
	local alt = now.wall + delta
	local altAware
	while true do
		alt = calcNaive(s, alt, fields, ctx)
		local e
		altAware, e = addZone(z, alt, now)
		if not e then
			return aware
		end
		if instant(z, altAware) > instant(z, now) then
			break
		end
		if alt >= w then
			return aware
		end
	end
	if instant(z, aware) > instant(z, altAware) then
		return altAware
	end
	return aware
end

local function calcNext(s: Schedule, z: Time.Zone, now: Aware, ctx: Ctx): Aware
	local f = s.fields
	if not f[DAY].star and not f[DOW].star and not s.nth and not s.nearest then
		local starField: Field = { star = true, list = {}, last = false }
		local a = table.clone(f)
		a[DOW] = starField
		local b = table.clone(f)
		b[DAY] = starField
		local function try(fs: { Field }): Aware?
			local ok, r = pcall(calcAware, s, z, now, fs, ctx)
			if ok then
				return r
			end
			if r == BadDate then
				return nil
			end
			error(r, 0)
		end
		local t1 = try(a)
		local t2 = try(b)
		if t1 == nil then
			if t2 == nil then
				noMatch()
			end
			return t2 :: Aware
		end
		if t2 == nil then
			return t1
		end
		return if t1.wall < (t2 :: Aware).wall then t1 else t2 :: Aware
	end
	return calcAware(s, z, now, f, ctx)
end

-- The first time after `after` (a Unix time; default now) at which the schedule fires, in
-- zone (default UTC). Schedules fire on whole minutes of the zone's wall clock, or whole
-- seconds for six fields. Raises a
-- "nomatch" error when nothing fires within 50 years.
function Cron.next(schedule: string | Schedule, after: number?, zone: string?): number
	local s = if type(schedule) == "string" then Cron.parse(schedule) else schedule :: Schedule
	local t: any = if after == nil then os.time() else after
	if typeof(t) == "integer" then
		t = integer.tonumber(t)
	end
	if type(t) ~= "number" or t ~= t then
		fail("type", "After must be a number")
	end
	if t < Time.MIN or t > Time.MAX then
		fail("range", "After is outside years 1 to 9999")
	end
	local z = Time.zone(zone)
	if s.never then
		fail("nomatch", "The schedule never fires within 50 years")
	end
	local now = fromInstant(z, t // 1)
	local ok, r = pcall(calcNext, s, z, now, { steps = 0 })
	if not ok then
		if r == BadDate then
			fail("nomatch", "The schedule never fires within 50 years")
		end
		error(r, 0)
	end
	local result = instant(z, r)
	if result > Time.MAX then
		fail("nomatch", "The schedule never fires before year 10000")
	end
	return result
end

-- Whether the schedule fires at time t (the minute holding t, or the second for six
-- fields), in zone.
function Cron.matches(schedule: string | Schedule, t: number, zone: string?): boolean
	local parsed, s = pcall(function()
		return if type(schedule) == "string" then Cron.parse(schedule) else schedule :: Schedule
	end)
	if not parsed then
		return false
	end
	if typeof(t) == "integer" then
		t = integer.tonumber(t)
	end
	if type(t) ~= "number" or t ~= t then
		fail("type", "Time must be a number")
	end
	local unit = if s.seconds then 1 else 60
	local m = (t // unit) * unit
	local ok, n = pcall(Cron.next, s, m - 1, zone)
	return ok and n == m
end

export type Every = {
	active: boolean,
	cancel: () -> (),
}

-- Calls fn(time) at every time the schedule fires, from now on, in zone. Returns a handle
-- whose cancel() stops it. handle.active is true until cancel() or until Cron.next raises
-- (a schedule with no more fire times), which also prints the error once. The task belongs
-- to the calling script, so it keeps running when lib_datetime alone is reloaded.
function Cron.every(schedule: string | Schedule, fn: (number) -> (), zone: string?): Every
	local s = if type(schedule) == "string" then Cron.parse(schedule) else schedule :: Schedule
	if type(fn) ~= "function" then
		fail("type", "Callback must be a function")
	end
	Time.zone(zone)
	local thread: thread? = nil
	local handle: Every
	handle = {
		active = true,
		cancel = function()
			handle.active = false
			if thread then
				pcall(task.cancel, thread)
			end
		end,
	}
	local last = os.time()
	local function arm()
		if not handle.active then
			return
		end
		local ok, at = pcall(Cron.next, s, last, zone)
		if not ok then
			handle.active = false
			local err: any = at
			print(
				'Cron.every("'
					.. s.expression
					.. '") stopped: '
					.. tostring(if type(err) == "table" then err.message else err)
			)
			return
		end
		thread = task.delay(math.max(at - os.time(), 0), function()
			while os.time() < at do
				task.wait(math.max(at - os.time(), 0.05))
			end
			if not handle.active then
				return
			end
			last = at
			task.spawn(fn, at)
			arm()
		end)
	end
	arm()
	return handle
end

return Cron
