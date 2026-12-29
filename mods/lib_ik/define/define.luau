--!strict
-- The gates that make things walk and reach, and the robots and arms that come with them.

local Gates = require("@lib_helpers/define/gates")
local Spec = require("@lib_helpers/define/spec")

local function text(key: string, source: string)
	return NSLOCTEXT("lib_ik", key, source)
end

local CATEGORY = text("category", "IK")

-- the hidden fields of the gates that turn joints
local RESTS: { [string]: { string } } = {
	leg = { "HipRest", "KneeRest" },
	arm = { "ShoulderRest", "ElbowRest", "WristRest" },
}
local FLAGS: { [string]: { string } } = {
	leg = { "Measured", "Cleared" },
	arm = { "Measured", "WristMeasured" },
}

for _, g in require("./gate_specs") do
	local fields: { any } = {}
	local optional: { [string]: boolean } = {}
	for _, p in g.ports do
		local key = `{g.id}_{string.lower(p.name)}`
		optional[p.name] = p.optional
		local field: any = {
			name = p.name,
			type = p.type,
			wire = if p.out then "output" else "input",
			displayName = text(key, p.label or Spec.label(p.name)),
			tooltip = text(key .. "_tip", p.tip),
			default = p.default,
			min = p.min,
			max = p.max,
		}
		if p.out then
			field.saved = false
		end
		table.insert(fields, field)
	end
	-- whether it got its text, which its owner may take off again
	table.insert(fields, {
		name = "Labeled",
		type = "boolean",
		default = false,
		visible = false,
		editable = false,
	})
	-- how the parts of a leg or an arm sit on their joints when those are not turned
	for _, name in RESTS[g.id] or {} do
		table.insert(fields, { name = name, type = "Rotator", visible = false, editable = false })
	end
	-- whether that is known, and whether the bricks of a leg go through things once it walks again
	for _, name in FLAGS[g.id] or {} do
		table.insert(fields, {
			name = name,
			type = "boolean",
			default = false,
			visible = false,
			editable = false,
		})
	end
	local displayName = text(g.id, g.name)
	local searchTags = text(g.id .. "_tags", g.tags)
	Content.Component.Define("lib_ik:" .. g.id, {
		displayName = displayName,
		summary = text(g.id .. "_summary", g.summary),
		category = CATEGORY,
		searchTags = searchTags,
		icon = "Component_Gate",
		-- made for its gate brick, so not in the component list
		playerSpawnable = false,
		fields = fields,
	})
	Gates.brick(`lib_ik:{g.id}_gate`, {
		-- the controller turns its build with the other one
		components = if g.id == "walker"
			then { "lib_ik:walker", "EntitySetAngularVelocity" }
			else { "lib_ik:" .. g.id },
		fields = fields,
		optional = optional,
		icon = "base:brick_icons/" .. g.icon,
		displayName = displayName,
		category = CATEGORY,
		searchTags = searchTags,
	})
end

Content.Prefab.Define("lib_ik:prefabs/walker", {
	file = "assets/prefabs/walker.brz",
	displayName = text("prefab_walker", "IK Walker - 6 Legs"),
	section = CATEGORY,
})

Content.Prefab.Define("lib_ik:prefabs/walker_rigid", {
	file = "assets/prefabs/walker_rigid.brz",
	displayName = text("prefab_walker_rigid", "IK Walker - 6 Legs (Rigid)"),
	section = CATEGORY,
})

Content.Prefab.Define("lib_ik:prefabs/small", {
	file = "assets/prefabs/small.brz",
	displayName = text("prefab_small", "IK Walker - 4 Legs"),
	section = CATEGORY,
})

Content.Prefab.Define("lib_ik:prefabs/small_rigid", {
	file = "assets/prefabs/small_rigid.brz",
	displayName = text("prefab_small_rigid", "IK Walker - 4 Legs (Rigid)"),
	section = CATEGORY,
})

Content.Prefab.Define("lib_ik:prefabs/biped", {
	file = "assets/prefabs/biped.brz",
	displayName = text("prefab_biped", "IK Walker - 2 Legs"),
	section = CATEGORY,
})

Content.Prefab.Define("lib_ik:prefabs/biped_rigid", {
	file = "assets/prefabs/biped_rigid.brz",
	displayName = text("prefab_biped_rigid", "IK Walker - 2 Legs (Rigid)"),
	section = CATEGORY,
})

Content.Prefab.Define("lib_ik:prefabs/arm", {
	file = "assets/prefabs/arm.brz",
	displayName = text("prefab_arm", "IK Arm"),
	section = CATEGORY,
})

Content.Prefab.Define("lib_ik:prefabs/arm_rigid", {
	file = "assets/prefabs/arm_rigid.brz",
	displayName = text("prefab_arm_rigid", "IK Arm (Rigid)"),
	section = CATEGORY,
})
