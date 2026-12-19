--!strict

local function text(key: string, source: string)
	return NSLOCTEXT("sql_test", key, source)
end

Content.Component.Define("sql_test:client", {
	displayName = text("client", "Database Client"),
	summary = text(
		"client_summary",
		"Runs SQL on the tables of a wired Database gate, "
			.. "Table gate or Map Var through sql's Lua API."
	),
	category = text("category", "Data - Database"),
	icon = "Component_Gate",
	fields = {
		{ name = "Exec", type = "exec", wire = "input", displayName = text("exec", "Exec") },
		{
			name = "Target",
			type = "Component",
			wire = "input",
			displayName = text("target", "Target"),
		},
		{
			name = "SQL",
			type = "string",
			wire = "input",
			default = "",
			displayName = text("sql", "SQL"),
		},
		{
			name = "Parameters",
			type = "Component",
			wire = "input",
			displayName = text("params", "Parameters"),
		},
		{
			name = "Result",
			type = "string",
			wire = "output",
			saved = false,
			default = "",
			displayName = text("result", "Result"),
		},
		{
			name = "ExecOut",
			type = "exec",
			wire = "output",
			displayName = text("exec_out", "Exec Out"),
		},
	},
})
Content.BrickAsset.Define("sql_test:client_gate", {
	gate = true,
	components = { "sql_test:client" },
	icon = "base:brick_icons/database",
})
