--!strict
-- The Big Number Limits rule, which hosts add in Edit Game to change the Big Numbers gates' limits.
-- define.luau defines it, and server/rule.luau reads it.

return {
	name = "Big Number Limits",
	summary = "Sets how much of each server tick the Big Numbers gates may use.",
	tags = "limits time tick performance bignum big numbers",
	icon = "gauge",
	fields = {
		{
			name = "gateMs",
			type = "number",
			default = 8,
			min = 0.1,
			max = 100,
			unit = "Milliseconds",
			displayName = "Gate Time Per Tick",
			tooltip = "Milliseconds of each server tick that all pure Big Numbers gates "
				.. "together may use. Gates past it wait for the next tick.",
		},
		{
			name = "workMs",
			type = "number",
			default = 4,
			min = 0.1,
			max = 100,
			unit = "Milliseconds",
			displayName = "Long Work Time Per Tick",
			tooltip = "Milliseconds of each server tick for the pure gates' long work and "
				.. "the Var gates' changes together. The rest goes on in later ticks.",
		},
	},
}
