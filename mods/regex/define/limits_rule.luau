--!strict
-- The Regex Limits rule, which hosts add in Edit Game to change the Regex gates' limits.
-- define.luau defines it, and server/rule.luau reads it.

return {
	name = "Regex Limits",
	summary = "Sets how much work the Regex gates may do.",
	tags = "limits time tick steps performance regex",
	icon = "gauge",
	fields = {
		{
			name = "steps",
			type = "integer",
			default = 90000,
			min = 1000,
			max = 1000000,
			displayName = "Pattern Steps",
			tooltip = 'Steps one regex call may take before it fails with "Pattern too '
				.. 'complex for this input". About 14,000 to 16,000 steps take a '
				.. "millisecond.",
		},
		{
			name = "gateMs",
			type = "number",
			default = 4,
			min = 0.1,
			max = 100,
			unit = "Milliseconds",
			displayName = "Gate Time Per Tick",
			tooltip = "Milliseconds of each server tick that all Regex gates together may "
				.. "use. Gates past it wait for the next tick.",
		},
	},
}
