--!nonstrict
-- Runs the pulse-driven Time gates through lib_helpers' gate runner. Each call reads its
-- inputs, calls the Lua API and returns its outputs; a failure writes the outputs'
-- defaults and the reason to Error, sets Failed and fires Exec Out either way.
--
-- Gate time is shared: once settings.tickSeconds of it is spent in a tick, later gates
-- wait for the next tick. The settings module is looked up on each call, so a content
-- reload that changes only it takes effect at once. For owners lib_helpers calls
-- restricted, each cron input text is at most RESTRICTED_TEXT bytes.

local Specs = require("../define/gate_specs")

local Gates = {}

local MAX_WAITING = 10000

local function settings()
	return require("./settings")
end

-- from start: lib_helpers' API and its coercions
local Helpers, int, str
local Time, Cron

local function zoneOf(c): string
	return str(c.Zone)
end

local function partsOut(p)
	return {
		Year = p.year,
		Month = p.month,
		Day = p.day,
		Hour = p.hour,
		Minute = p.minute,
		Second = p.second,
		Weekday = p.weekday,
	}
end

local RUN = {}

function RUN.current_date_time(c)
	local t = os.time()
	local out = partsOut(Time.parts(t, zoneOf(c)))
	out.UnixTime = t
	return out
end

function RUN.date_parts(c)
	local p = Time.parts(int(c.UnixTime), zoneOf(c))
	local out = partsOut(p)
	out.DayOfYear = p.yearDay
	out.Offset = p.offset
	out.DaylightSaving = p.dst
	out.Abbreviation = p.abbreviation
	return out
end

function RUN.make_time(c)
	return {
		UnixTime = Time.make({
			year = int(c.Year),
			month = int(c.Month),
			day = int(c.Day),
			hour = int(c.Hour),
			minute = int(c.Minute),
			second = int(c.Second),
			fold = if c.Later == true then 1 else 0,
		}, zoneOf(c)),
	}
end

function RUN.parse_date(c)
	local t, off = Time.parse(str(c.Text), zoneOf(c))
	return { UnixTime = t // 1, Offset = off }
end

function RUN.format_date_zone(c)
	local s = Time.format(int(c.UnixTime), str(c.Format), zoneOf(c))
	if #s > Helpers.FIELD_BYTES then
		return false, "The text is longer than 32,768 bytes"
	end
	return { Text = s }
end

function RUN.add_to_date(c)
	return {
		Result = Time.add(
			int(c.UnixTime),
			{ months = int(c.Months), days = int(c.Days) },
			zoneOf(c)
		),
	}
end

local function after(c): number
	local a = int(c.After)
	return if a == 0 then os.time() else a
end

-- bytes of a cron input text, for owners lib_helpers calls restricted
local RESTRICTED_TEXT = 256

-- the reason when one of texts is too long for c's owner, else nil
local function tooLong(c, texts: { string }): string?
	for _, v in texts do
		if #v > RESTRICTED_TEXT then
			if Helpers.restricted(c) then
				return `Each input is at most {RESTRICTED_TEXT} bytes for owners without `
					.. "the Bypass Applicator Limits permission"
			end
			return nil
		end
	end
	return nil
end

function RUN.cron_next(c)
	local expr, zone = str(c.Expression), zoneOf(c)
	local why = tooLong(c, { expr, zone })
	if why then
		return false, why
	end
	return { Next = Cron.next(expr, after(c), zone) }
end

function RUN.cron_fields_next(c)
	local fields = {
		str(c.Minute),
		str(c.Hour),
		str(c.DayOfMonth),
		str(c.Month),
		str(c.DayOfWeek),
		str(c.Second),
		zoneOf(c),
	}
	local why = tooLong(c, fields)
	if why then
		return false, why
	end
	local expr = Cron.fromFields(fields[1], fields[2], fields[3], fields[4], fields[5], fields[6])
	return { Next = Cron.next(expr, after(c), fields[7]) }
end

Gates.RUN = RUN

function Gates.start(helpers)
	Helpers = helpers
	int, str = Helpers.int, Helpers.str
	Time, Cron = require("./time"), require("./cron")
	Gates.kit = Helpers.gates({
		mod = "lib_datetime",
		specs = Specs,
		run = RUN,
		tickSeconds = function()
			return settings().tickSeconds
		end,
		maxWaiting = MAX_WAITING,
		name = "Time",
	})
	Gates.kit:start()
end

return Gates
