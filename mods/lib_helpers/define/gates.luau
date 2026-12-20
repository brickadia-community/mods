--!strict
-- The gate definer: turns a mod's gate specs (see spec.luau) into one component and one
-- gate brick per gate. The components stay out of the component list unless the spec or
-- the componentList option asks for it, as they're made for their gate bricks. Exec gates
-- get an Exec input first and Exec Out and Failed outputs last. Ports marked optional are
-- ones a gate doesn't always need: the gate brick has physical ports for the others only,
-- and optional ports are wired from the gate's own wire menu. Localization keys use the
-- mod's namespace: the gate id, id .. "_summary", id .. "_tags", id .. "_" ..
-- port name in lowercase, and that key .. "_tip".

local Spec = require("./spec")

local Gates = {}

-- What Gates.brick builds a gate brick from.
export type Brick = {
	-- the brick's components, the gate's own first
	components: { string },
	-- the fields of the gate's component, as Content.Component.Define takes them
	fields: { { [string]: any } },
	-- the names of the fields with no physical port
	optional: { [string]: boolean },
	-- a base:brick_icons id
	icon: string,
	-- the gate component's display name, category, and search tags, already localized
	displayName: any,
	category: any?,
	searchTags: any?,
}

-- The catalog tab of the game's own gate bricks
local GATE_TAB = "Wires - Circuits"

-- Defines the gate brick id. A gate with optional ports gets the game's gate template for
-- its other ports, so only those have a physical port; any other gate brick, and one whose
-- physical ports no template fits, is built by the game from all its ports.
function Gates.brick(id: string, brick: Brick)
	local template, ports = Spec.template(brick.fields, brick.optional)
	if not template then
		Content.BrickAsset.Define(id, {
			gate = true,
			components = brick.components,
			icon = brick.icon,
		})
		return
	end
	-- templates are unplaceable and out of the catalog, which derived bricks inherit
	Content.BrickAsset.Derive(template, id, {
		unplaceable = false,
		displayName = brick.displayName,
		category = brick.category,
		tab = GATE_TAB,
		searchTags = brick.searchTags,
		components = brick.components,
		icon = brick.icon,
		wirePorts = ports,
	})
end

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
		local optional: { [string]: boolean } = {}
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
			if p.optional then
				optional[p.name] = true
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
		local displayName = text(id, g.name)
		local categoryText = if categoryName then category(categoryName) else nil
		local searchTags = text(id .. "_tags", g.tags)
		Content.Component.Define(mod .. ":" .. id, {
			displayName = displayName,
			summary = text(id .. "_summary", g.summary),
			category = categoryText,
			searchTags = searchTags,
			icon = "Component_Gate",
			pure = if exec then nil else true,
			playerSpawnable = listed,
			fields = fields,
		})
		Gates.brick(mod .. ":" .. id .. "_gate", {
			components = { mod .. ":" .. id },
			fields = fields,
			optional = optional,
			icon = "base:brick_icons/" .. g.icon,
			displayName = displayName,
			category = categoryText,
			searchTags = searchTags,
		})
	end
end

return Gates
