--!strict
-- The Time gates that run on a pulse, as plain data in lib_helpers' gate spec format.
-- define.luau turns each entry into a component and a gate brick; server/gates.luau runs
-- each id. Every gate also gets an Exec input, an Exec Out output and a boolean Failed
-- output, which the ports lists leave out. The two Cron Trigger gates are in
-- trigger_specs.luau.

local Spec = require("@lib_helpers/define/spec")
local In, Out = Spec.In, Spec.Out

local P = require("./ports")

local DATES = "Time - Dates"
local CRON = "Time - Cron"

local function parts(prefix: string): { Port }
	return {
		Out.int("Year", 0, prefix .. "year, such as 2027."),
		Out.int("Month", 0, prefix .. "month, from 1 (January) to 12."),
		Out.int("Day", 0, prefix .. "day of the month, from 1 to 31."),
		Out.int("Hour", 0, prefix .. "hour, from 0 to 23."),
		Out.int("Minute", 0, prefix .. "minute, from 0 to 59."),
		Out.int("Second", 0, prefix .. "second, from 0 to 59."),
		Out.int("Weekday", 0, prefix .. "day of the week, from 0 (Sunday) to 6 (Saturday)."),
	}
end

local function concat(...: { Port }): { Port }
	local out = {}
	for _, list in { ... } do
		for _, p in list do
			table.insert(out, p)
		end
	end
	return out
end

local gates = {
	{
		id = "current_date_time",
		name = "Get Current Date Time",
		icon = "clock",
		exec = true,
		summary = "Outputs the current time as a Unix time and as calendar parts in Zone.",
		tags = "now current date time clock today year month day hour",
		category = DATES,
		ports = concat(
			{ P.ZONE, Out.int("UnixTime", 0, "The current Unix time, in whole seconds.") },
			parts("The "),
			{ P.ERROR }
		),
	},
	{
		id = "date_parts",
		name = "Date Parts",
		icon = "calendar-days",
		exec = true,
		summary = "Splits a Unix time into its year, month, "
			.. "day, hour, minute, second and weekday in Zone.",
		tags = "date parts split calendar year month day weekday hour",
		category = DATES,
		ports = concat({ P.UNIX_TIME, P.ZONE }, parts("The "), {
			Out.int("DayOfYear", 0, "The day of the year, from 1 to 366."),
			Out.int(
				"Offset",
				0,
				"Seconds Zone is ahead of UTC at that time. Add it to Unix Time "
					.. "and use Format Date with Use UTC to show the local time."
			),
			Out.bool(
				"DaylightSaving",
				false,
				"True when daylight saving time is in effect in Zone at that time."
			),
			Out.str(
				"Abbreviation",
				"",
				"The zone's abbreviation at that time, such as EST or CEST."
			),
			P.ERROR,
		}),
	},
	{
		id = "make_time",
		name = "Make Time",
		icon = "calendar-check",
		exec = true,
		summary = "Builds a Unix time from a calendar date and a wall clock time in Zone.",
		tags = "make build time date calendar year month day unix",
		category = DATES,
		ports = {
			In.int("Year", 2000, "The year, from 1 to 9999."),
			In.int("Month", 1, "The month, from 1 (January) to 12."),
			In.int("Day", 1, "The day of the month, from 1 to the month's last day."),
			In.int("Hour", 0, "The hour, from 0 to 23."),
			In.int("Minute", 0, "The minute, from 0 to 59."),
			In.int("Second", 0, "The second, from 0 to 59."),
			P.ZONE,
			In.bool(
				"Later",
				false,
				"Whether a wall time that happens twice, when clocks go back, "
					.. "means its second occurrence. A time skipped when clocks "
					.. "go forward uses the offset from before the change."
			),
			Out.int("UnixTime", 0, "The Unix time of that wall clock reading."),
			P.ERROR,
		},
	},
	{
		id = "parse_date",
		name = "Parse Date",
		icon = "file-lines",
		exec = true,
		summary = "Reads an ISO 8601 date and time, such as 2027-01-15T09:30:00Z, as a Unix time.",
		tags = "parse read iso 8601 date time text string timestamp",
		category = DATES,
		ports = {
			In.str(
				"Text",
				"",
				"A date such as 2027-01-15 or 2027-W02-5, optionally T or a space and "
					.. "a time such as 09:30:15.5, then Z or an offset such as +05:30."
			),
			In.str(
				"Zone",
				"UTC",
				"The zone for text without an offset: an IANA name such as America/New_York, "
					.. "UTC, or a fixed offset such as +05:30. Empty means UTC."
			),
			Out.int("UnixTime", 0, "The Unix time, rounded down to a whole second."),
			Out.int(
				"Offset",
				0,
				"Seconds ahead of UTC that the text gave or Zone had at that time."
			),
			P.ERROR,
		},
	},
	{
		id = "format_date_zone",
		name = "Format Date in Zone",
		icon = "globe",
		exec = true,
		summary = "Writes a Unix time as text in Zone, "
			.. "with the placeholders of the Format Date gate.",
		tags = "format date time text zone strftime string display",
		category = DATES,
		ports = {
			P.UNIX_TIME,
			In.str(
				"Format",
				"%Y-%m-%d %H:%M:%S",
				"Text with placeholders: %Y year, %m month, %d day, %H hour, %M minute, "
					.. "%S second, %A weekday, %B month name, %p AM or PM, %% a percent sign."
			),
			P.ZONE,
			Out.str("Text", "", "The formatted text."),
			P.ERROR,
		},
	},
	{
		id = "add_to_date",
		name = "Add To Date",
		icon = "calendar-plus",
		exec = true,
		summary = "Adds calendar months and days to a Unix "
			.. "time in Zone and keeps its wall clock time.",
		tags = "add date months days calendar shift plus later",
		category = DATES,
		ports = {
			P.UNIX_TIME,
			In.int(
				"Months",
				0,
				"Months to add; negative goes back. A day past the "
					.. "end of the new month becomes its last day."
			),
			In.int("Days", 0, "Days to add after the months; negative goes back."),
			P.ZONE,
			Out.int("Result", 0, "The Unix time with the same wall clock time on the new date."),
			P.ERROR,
		},
	},
	{
		id = "cron_next",
		name = "Cron Next",
		icon = "forward-step",
		exec = true,
		summary = "Finds the first time later than After at which a cron Expression fires in Zone.",
		tags = "cron schedule next time crontab timer repeat",
		category = CRON,
		ports = {
			P.EXPRESSION,
			In.int("After", 0, "The Unix time to search from. 0 means the current time."),
			P.ZONE,
			P.NEXT,
			P.ERROR,
		},
	},
	{
		id = "cron_fields_next",
		name = "Cron Next From Fields",
		icon = "forward",
		exec = true,
		summary = "Finds the first time later than After at "
			.. "which a cron schedule given field by field fires.",
		tags = "cron schedule next fields second minute hour day crontab",
		category = CRON,
		ports = concat(P.FIELDS, {
			In.int("After", 0, "The Unix time to search from. 0 means the current time."),
			P.ZONE,
			P.NEXT,
			P.ERROR,
		}),
	},
}

return gates
