--!strict
-- The ID Limits rule, which hosts add in Edit Game to change the ID gates' limits.
-- define.luau defines it, and server/rule.luau reads it.

return {
	name = "ID Limits",
	summary = "Sets how much of each server tick the ID gates may use.",
	tags = "limits time tick performance id uuid",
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
			tooltip = "Milliseconds of each server tick that all ID gates together may "
				.. "use. Gates past it wait for the next tick.",
		},
	},
}
