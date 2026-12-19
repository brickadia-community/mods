--!strict

local function text(key: string, source: string)
	return NSLOCTEXT("example_gate", key, source)
end

-- The component: its ports and catalog text.
Content.Component.Define("example_gate:array_average", {
	displayName = text("array_average", "Array Average"),
	summary = text(
		"array_average_summary",
		"Outputs the average of the numbers in the Array Var wired to Array "
			.. "on each execution pulse. Skips entries that aren't numbers."
	),
	category = text("category", "Math - Advanced"),
	searchTags = text("array_average_tags", "average mean array list numbers"),
	icon = "Component_Gate",
	fields = {
		{
			name = "Exec",
			type = "exec",
			wire = "input",
			displayName = text("exec", "Exec"),
		},
		{
			name = "Array",
			type = "Component",
			wire = "input",
			displayName = text("array", "Array"),
			tooltip = text("array_tip", "An Array Var Ref holding the numbers to average."),
		},
		{
			name = "Average",
			type = "number",
			default = 0,
			wire = "output",
			saved = false,
			displayName = text("average", "Average"),
		},
		{
			name = "Count",
			type = "integer",
			default = 0,
			wire = "output",
			saved = false,
			displayName = text("count", "Count"),
		},
		{
			name = "ExecOut",
			type = "exec",
			wire = "output",
			displayName = text("exec_out", "Exec Out"),
		},
		{
			name = "Failed",
			type = "boolean",
			wire = "output",
			saved = false,
			displayName = text("failed", "Failed"),
			tooltip = text("failed_tip", "Whether the last pulse found no numbers to average."),
		},
	},
})

-- The gate brick players place. gate = true builds it from the component's ports.
Content.BrickAsset.Define("example_gate:array_average_gate", {
	gate = true,
	components = { "example_gate:array_average" },
	icon = "base:brick_icons/chart-line",
})
