--!strict
-- The Date Time Limits rule, which hosts add in Edit Game to change the Time gates' limits.
-- define.luau defines it, and server/rule.luau reads it.

return {
	name = "Date Time Limits",
	summary = "Sets how much work the Time gates and Cron Triggers may do.",
	tags = "limits time tick cron trigger performance",
	icon = "gauge",
	fields = {
		{
			name = "gateMs",
			type = "number",
			default = 2,
			min = 0.1,
			max = 100,
			unit = "Milliseconds",
			displayName = "Gate Time Per Tick",
			tooltip = "Milliseconds of each server tick that all pulsed Time gates "
				.. "together may use. Gates past it wait for the next tick.",
		},
		{
			name = "triggerMs",
			type = "number",
			default = 2,
			min = 0.1,
			max = 100,
			unit = "Milliseconds",
			displayName = "Trigger Time Per Tick",
			tooltip = "Milliseconds of each server tick that all Cron Triggers together "
				.. "may spend reading their inputs and working out their next times. "
				.. "Triggers past it wait for the next tick.",
		},
		{
			name = "firesPerTick",
			type = "integer",
			default = 1000,
			min = 1,
			max = 100000,
			displayName = "Trigger Fires Per Tick",
			tooltip = "Cron Triggers that may fire in one tick. When more are due at once, "
				.. "the rest fire on the ticks after, earliest first.",
		},
		{
			name = "catchUpSeconds",
			type = "integer",
			default = 3600,
			min = 1,
			max = 604800,
			unit = "Seconds",
			displayName = "Skip Missed Fires After",
			tooltip = "A trigger that falls this many seconds behind, as on a paused or "
				.. "stalled server, skips the fire times it missed instead of firing "
				.. "each of them, one per tick.",
		},
	},
}
