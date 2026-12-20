--!strict
-- The SQL Limits rule, which hosts add in Edit Game to change the SQL gates' limits.
-- define.luau defines it, and server/rule.luau reads it.

return {
	name = "SQL Limits",
	summary = "Sets how much of each server tick the SQL gates may use.",
	tags = "limits time tick performance sql database",
	icon = "gauge",
	fields = {
		{
			name = "gateMs",
			type = "number",
			default = 4,
			min = 0.1,
			max = 100,
			unit = "Milliseconds",
			displayName = "Gate Time Per Tick",
			tooltip = "Milliseconds of each server tick that all SQL gates and table reads "
				.. "together may use. Runs past it wait for the next tick.",
		},
	},
}
