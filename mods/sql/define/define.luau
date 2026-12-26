--!strict

local function text(key: string, source: string)
	return NSLOCTEXT("sql", key, source)
end

local GateSpecs = require("./gate_specs")
local Gates = require("@lib_helpers/define/gates")
local Spec = require("@lib_helpers/define/spec")

local KINDS = {
	string = "string",
	integer = "integer",
	boolean = "boolean",
	component = "Component",
	array = "Component",
	map = "Component",
}

local categories: { [string]: any } = {}
local function category(name: string)
	if not categories[name] then
		local key = "category_" .. string.lower((string.gsub(name, "[^%w]+", "_")))
		categories[name] = text(key, name)
	end
	return categories[name]
end

local function port(id: string, p: Spec.Port)
	local name, display, kind, default, tip = p.name, p.display, p.kind, p.default, p.tooltip
	local output, setting = p.output, p.setting
	local key = id .. "_" .. string.lower(name)
	local f: { [string]: any } = {
		name = name,
		type = assert(KINDS[kind], "unknown port kind " .. kind),
		displayName = text(key, display),
	}
	if output then
		f.wire = "output"
		f.saved = false
		if kind ~= "component" then
			f.default = if kind == "string" then "" elseif kind == "boolean" then false else 0
		end
	elseif setting then
		f.default = default
	else
		f.wire = "input"
		if default ~= nil then
			f.default = default
		end
	end
	if tip then
		f.tooltip = text(key .. "_tip", tip)
	end
	for k, v in p.extra or {} do
		f[k] = v
	end
	return f
end

for _, g in GateSpecs do
	local fields: { any } = {}
	if g.exec then
		table.insert(fields, {
			name = "Exec",
			type = "exec",
			wire = "input",
			displayName = text("gate_exec", "Exec"),
		})
	end
	local optional: { [string]: boolean } = {}
	for _, p in Spec.ports(g) do
		table.insert(fields, port(g.id, p))
		if p.optional then
			optional[p.name] = true
		end
	end
	if g.exec or g.fires then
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
			default = false,
			displayName = text("gate_failed", "Failed"),
			tooltip = if g.fires
				then text(
					g.id .. "_failed_tip",
					"True when Statement failed for the last change, false when it worked. "
						.. "Exec Out fires either way."
				)
				else text(
					"gate_failed_tip",
					"True when the last run failed, false when it worked. "
						.. "Exec Out fires either way."
				),
		})
	end
	-- a gate with pages keeps Header and its first part's pages in its own component, and each
	-- further part's pages in a hidden component of its own on the same brick, numbered on
	local components = { "sql:" .. g.id }
	local function page(name: string)
		return {
			name = name,
			type = "string",
			default = "",
			maxBytes = 32768,
			editable = false,
			visible = false,
		}
	end
	if g.pages then
		table.insert(fields, page("Header"))
		local n = 0
		for part, count in g.pages do
			local list = if part == 1 then fields else {}
			for _ = 1, count do
				n += 1
				table.insert(list, page("Page" .. n))
			end
			if part > 1 then
				local id = string.format("sql:%s_%d", g.id, part)
				Content.Component.Define(id, {
					displayName = text(g.id .. "_" .. part, g.name .. " Pages " .. part),
					category = category(g.category),
					icon = "Component_Gate",
					playerSpawnable = false,
					fields = list,
				})
				table.insert(components, id)
			end
		end
	end
	local displayName = text(g.id, g.name)
	local searchTags = text(g.id .. "_tags", g.tags)
	Content.Component.Define("sql:" .. g.id, {
		displayName = displayName,
		summary = text(g.id .. "_summary", g.summary),
		category = category(g.category),
		searchTags = searchTags,
		icon = "Component_Gate",
		-- made for its gate brick, so not in the component list
		playerSpawnable = false,
		fields = fields,
	})
	Gates.brick("sql:" .. g.id .. "_gate", {
		components = components,
		fields = fields,
		optional = optional,
		icon = "base:brick_icons/" .. g.icon,
		displayName = displayName,
		category = category(g.category),
		searchTags = searchTags,
	})
end

-- the SQL Limits rule, which hosts add in Edit Game
require("@lib_helpers/define/rules").define("sql", "limits", require("./limits_rule"))
