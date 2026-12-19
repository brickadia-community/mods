--!strict
-- The two Cron Trigger gates, in the same spec format as gate_specs.luau. They have no
-- Exec input: the server fires Exec Out at each time the schedule fires. define.luau adds
-- Exec Out and Failed after these ports.

local P = require("./ports")

local CRON = "Time - Cron"

local triggers = {
	{
		id = "cron_trigger",
		name = "Cron Trigger",
		icon = "alarm-clock",
		exec = false,
		summary = "Fires Exec Out each time a cron Expression matches in Zone, "
			.. "once per matching minute, or second with a seconds field.",
		tags = "cron trigger schedule timer alarm crontab every daily",
		category = CRON,
		ports = { P.EXPRESSION, P.ZONE, P.ENABLED, P.TRIGGER_NEXT, P.ERROR },
	},
	{
		id = "cron_fields_trigger",
		name = "Cron Trigger From Fields",
		icon = "bell",
		exec = false,
		summary = "Fires Exec Out at each second a cron schedule given field "
			.. "by field matches; a Second of 0 fires once per matching minute.",
		tags = "cron trigger schedule fields timer alarm second minute hour",
		category = CRON,
		ports = {
			P.SECOND_FIELD,
			P.MINUTE_FIELD,
			P.HOUR_FIELD,
			P.DAY_FIELD,
			P.MONTH_FIELD,
			P.WEEKDAY_FIELD,
			P.ZONE,
			P.ENABLED,
			P.TRIGGER_NEXT,
			P.ERROR,
		},
	},
}

return triggers
