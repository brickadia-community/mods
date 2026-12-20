--!strict
-- The JSON Limits rule, which hosts add in Edit Game to change the JSON gates' limits.
-- define.luau defines it, and server/rule.luau reads it.

return {
	name = "JSON Limits",
	summary = "Sets how much work the JSON gates may do.",
	tags = "limits time tick steps performance json",
	icon = "gauge",
	fields = {
		{
			name = "steps",
			type = "integer",
			default = 50000,
			min = 1000,
			max = 1000000,
			displayName = "Query Steps",
			tooltip = 'Steps one JSON Query run may take before it fails with "query too '
				.. 'complex". About 5,000 to 19,000 steps take a millisecond.',
		},
		{
			name = "gateMs",
			type = "number",
			default = 4,
			min = 0.1,
			max = 100,
			unit = "Milliseconds",
			displayName = "Gate Time Per Tick",
			tooltip = "Milliseconds of each server tick that all JSON gates together may "
				.. "use. Gates past it wait for the next tick.",
		},
	},
}
