--!strict
-- The Time gates: the pulse-driven ones from gate_specs.luau through lib_helpers' gate
-- definer, and the two Cron Trigger gates, which have no Exec input, defined here in the
-- same style. Then the Date Time Limits rule, from limits_rule.luau.

local Gates = require("@lib_helpers/define/gates")
local Spec = require("@lib_helpers/define/spec")

Gates.define("lib_datetime", require("./gate_specs"))

local MOD = "lib_datetime"

local function text(key: string, source: string)
	return NSLOCTEXT(MOD, key, source)
end

local KINDS = { string = "string", integer = "integer", boolean = "boolean" }

for _, g in require("./trigger_specs") do
	local id: string = g.id
	local fields: { any } = {}
	for _, p in Spec.ports(g) do
		local output = p.output
		local key = id .. "_" .. string.lower(p.name)
		local f: { [string]: any } = {
			name = p.name,
			type = assert(KINDS[p.kind], p.kind),
			wire = if output then "output" else "input",
			displayName = text(key, p.display),
			default = p.default,
			tooltip = if p.tooltip then text(key .. "_tip", p.tooltip) else nil,
		}
		if output then
			f.saved = false
		end
		table.insert(fields, f)
	end
	table.insert(fields, {
		name = "ExecOut",
		type = "exec",
		wire = "output",
		displayName = text("gate_exec_out", "Exec Out"),
	})
	table.insert(fields, {
		name = "Failed",
		type = "boolean",
		wire = "output",
		saved = false,
		displayName = text("gate_failed", "Failed"),
		tooltip = text(
			"trigger_failed_tip",
			"True when the schedule or zone is not valid; Exec Out then never fires."
		),
	})
	Content.Component.Define(MOD .. ":" .. id, {
		displayName = text(id, g.name),
		summary = text(id .. "_summary", g.summary),
		category = text("category_time_cron", g.category),
		searchTags = text(id .. "_tags", g.tags),
		icon = "Component_Gate",
		-- made for its gate brick, so not in the component list
		playerSpawnable = false,
		fields = fields,
	})
	Content.BrickAsset.Define(MOD .. ":" .. id .. "_gate", {
		gate = true,
		components = { MOD .. ":" .. id },
		icon = "base:brick_icons/" .. g.icon,
	})
end

-- the Date Time Limits rule, which hosts add in Edit Game
require("@lib_helpers/define/rules").define("lib_datetime", "limits", require("./limits_rule"))
