--!strict
-- A rule for lib_helpers' own tests of Helpers.rule, hidden from the Edit Game catalog.

return {
	name = "lib_helpers Test Rule",
	summary = "Holds values for lib_helpers' tests. Hosts have no use for it.",
	hideInCatalog = true,
	fields = {
		{
			name = "steps",
			type = "integer",
			default = 7,
			min = 1,
			max = 1000,
			displayName = "Steps",
		},
		{ name = "on", type = "boolean", default = true, displayName = "On" },
		{ name = "speed", type = "number", default = 1.5, displayName = "Speed" },
	},
}
