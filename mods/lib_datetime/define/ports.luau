--!strict
-- Ports shared by the Time gates, as In.* and Out.* calls from lib_helpers' define/spec.

local Spec = require("@lib_helpers/define/spec")
local In, Out = Spec.In, Spec.Out

local P = {}

P.ZONE = In.str(
	"Zone",
	"UTC",
	"A time zone: an IANA name such as America/New_York or Europe/Berlin, "
		.. "UTC, or a fixed offset such as +05:30. Empty means UTC."
)
P.UNIX_TIME =
	In.int("UnixTime", 0, "Seconds since 1970-01-01 00:00 UTC, as Get Unix Epoch outputs.")
P.ERROR = Out.str("Error", "", "Why the last run failed, or empty.")

P.EXPRESSION = In.str(
	"Expression",
	"0 9 * * MON",
	"Five fields: minute, hour, day of month, month and day of week. 0 9 * * MON is "
		.. "09:00 every Monday; @hourly, @daily, @weekly, @monthly and @yearly also work. "
		.. "A sixth field in front is the second: */10 * * * * * is every 10 seconds."
)

-- the cron fields, one input each; empty means *, except Second, where it means 0
P.SECOND_FIELD = In.str(
	"Second",
	"0",
	"Seconds from 0 to 59, in the same forms as Minute: 0 fires at the start of "
		.. "the minute, */10 every 10 seconds, and * every second. Empty means 0."
)
P.MINUTE_FIELD = In.str(
	"Minute",
	"*",
	"Minutes from 0 to 59: *, a number, a range 0-29, a list 0,30 "
		.. "or a step such as */15 (every 15 minutes). Empty means *."
)
P.HOUR_FIELD = In.str(
	"Hour",
	"*",
	"Hours from 0 to 23: *, a number, a range, a list 9,12,18 or a step such as */2. "
		.. "9-17 is every hour from 09:00 to 17:00. Empty means *."
)
P.DAY_FIELD = In.str(
	"DayOfMonth",
	"*",
	"Days from 1 to 31: *, a number, a range 1-7, a list 1,15, a step */10, "
		.. "L for the last day or 15W for the weekday nearest the 15th. Empty means *."
)
P.MONTH_FIELD = In.str(
	"Month",
	"*",
	"Months from 1 to 12 or JAN to DEC: *, a number, a range JUN-AUG, a list 1,7 "
		.. "or a step such as */3 (January, April, July and October). Empty means *."
)
P.WEEKDAY_FIELD = In.str(
	"DayOfWeek",
	"*",
	"Days from 0 to 6 or SUN to SAT, and 7 is Sunday too: *, a range MON-FRI, a list SAT,SUN, "
		.. "FRI#2 for the second Friday or L5 for the last Friday. Empty means *."
)

P.FIELDS =
	{ P.SECOND_FIELD, P.MINUTE_FIELD, P.HOUR_FIELD, P.DAY_FIELD, P.MONTH_FIELD, P.WEEKDAY_FIELD }

P.NEXT = Out.int("Next", 0, "The next Unix time the schedule fires; 0 when it never does.")

P.ENABLED = In.bool(
	"Enabled",
	true,
	"Whether the trigger fires. While off, Exec Out never fires and Next is 0; when it turns on "
		.. "again, the schedule counts from that time, and times missed while off are skipped."
)
P.TRIGGER_NEXT = Out.int(
	"Next",
	0,
	"The next Unix time the trigger fires; 0 when it never does or Enabled is off."
)

return P
