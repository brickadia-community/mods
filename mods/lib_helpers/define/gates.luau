--!strict
-- The gate definer: turns a mod's gate specs (see spec.luau) into one component and one
-- gate brick per gate. The components stay out of the component list unless the spec or
-- the componentList option asks for it, as they're made for their gate bricks. Exec gates
-- get an Exec input first and Exec Out and Failed outputs last. Ports marked omni are ones
-- a gate doesn't always need; the brick still has a physical port for each. Localization
-- keys use the mod's namespace: the gate id, id .. "_summary", id .. "_tags", id .. "_" ..
-- port name in lowercase, and that key .. "_tip".

local Spec = require("./spec")

local Gates = {}

export type Options = {
	-- the category of gates whose spec has none
	category: string?,
	-- whether gates whose spec has no exec flag are exec gates
	exec: boolean?,
	-- field tables put right after Exec on every gate, already localized
	leading: { { [string]: any } }?,
	-- whether gates whose spec has no componentList flag show their component in the
	-- component list, so players can add it to other bricks
	componentList: boolean?,
}

function Gates.define(mod: string, specs: { any }, options: Options?)
	local opts: Options = options or {}
	local function text(key: string, source: string)
		return NSLOCTEXT(mod, key, source)
	end
	local categories: { [string]: any } = {}
	local function category(name: string)
		if not categories[name] then
			local key = "category_" .. string.lower((string.gsub(name, "[^%w]+", "_")))
			categories[name] = text(key, name)
		end
		return categories[name]
	end
	for _, g in specs do
		local id: string = g.id
		local exec = Spec.isExec(g, opts.exec)
		local fields: { any } = {}
		local omni: { [string]: boolean } = {}
		if exec then
			table.insert(fields, {
				name = "Exec",
				type = "exec",
				wire = "input",
				displayName = text("gate_exec", "Exec"),
			})
			for _, f in opts.leading or {} do
				table.insert(fields, f)
			end
		end
		for _, p in Spec.ports(g) do
			local key = id .. "_" .. string.lower(p.name)
			local f: { [string]: any } = {
				name = p.name,
				type = Spec.KINDS[p.kind],
				wire = if p.output then "output" elseif p.setting then nil else "input",
				displayName = text(key, p.display),
			}
			if p.output then
				f.saved = false
			end
			if p.default ~= nil then
				f.default = p.default
			end
			if p.tooltip then
				f.tooltip = text(key .. "_tip", p.tooltip)
			end
			for k, v in p.extra or {} do
				f[k] = v
			end
			if p.omni then
				omni[p.name] = true
			end
			table.insert(fields, f)
		end
		if exec then
			table.insert(fields, {
				name = "ExecOut",
				type = "exec",
				wire = "output",
				displayName = text("gate_exec_out", "Exec Out"),
			})
			if Spec.hasFailed(g, opts.exec) then
				table.insert(fields, {
					name = "Failed",
					type = "boolean",
					wire = "output",
					saved = false,
					displayName = text("gate_failed", "Failed"),
					tooltip = text("gate_failed_tip", "True when the gate fails"),
				})
			end
		end
		local categoryName = g.category or opts.category
		local listed = if g.componentList ~= nil
			then g.componentList
			else opts.componentList == true
		Content.Component.Define(mod .. ":" .. id, {
			displayName = text(id, g.name),
			summary = text(id .. "_summary", g.summary),
			category = if categoryName then category(categoryName) else nil,
			searchTags = text(id .. "_tags", g.tags),
			icon = "Component_Gate",
			pure = if exec then nil else true,
			playerSpawnable = listed,
			fields = fields,
		})
		Content.BrickAsset.Define(mod .. ":" .. id .. "_gate", {
			gate = true,
			components = { mod .. ":" .. id },
			icon = "base:brick_icons/" .. g.icon,
			-- no wirePorts: the game builds the brick from all its ports, so a gate brick
			-- given fewer keeps every port's place on its body but connects only some
		})
	end
end

return Gates
