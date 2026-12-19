--!strict
-- The rule definer: turns a spec with a field list into a game rule that hosts add and set in
-- Edit Game. The server reads the rule's values with Helpers.rule and the same field list.
-- Localization keys use the mod's namespace: the rule id, id .. "_summary", id .. "_tags",
-- id .. "_" .. field name in lowercase, and that key .. "_tip".

local Rules = {}

export type Field = {
	name: string,
	-- "boolean", "integer", "number", "string" or any other script field type
	type: string,
	-- the value of a new rule, and the value Helpers.rule gives while no rule is added
	default: any,
	displayName: string,
	tooltip: string?,
	-- any other field settings, such as min, max or unit, are copied onto the field
	[string]: any,
}

export type Spec = {
	name: string,
	summary: string,
	tags: string?,
	tab: string?,
	category: string?,
	-- a Font Awesome icon name
	icon: string?,
	hideInCatalog: boolean?,
	fields: { Field },
}

-- Defines the rule mod .. ":" .. id from spec.
function Rules.define(mod: string, id: string, spec: Spec)
	local function text(key: string, source: string)
		return NSLOCTEXT(mod, key, source)
	end
	local fields = {}
	for _, f in spec.fields do
		local field: { [string]: any } = table.clone(f :: any)
		local key = id .. "_" .. string.lower(f.name)
		field.displayName = text(key, f.displayName)
		field.tooltip = if f.tooltip then text(key .. "_tip", f.tooltip) else nil
		table.insert(fields, field)
	end
	Content.GameRule.Define(mod .. ":" .. id, {
		displayName = text(id, spec.name),
		summary = text(id .. "_summary", spec.summary),
		searchTags = if spec.tags then text(id .. "_tags", spec.tags) else nil,
		tab = if spec.tab then text(id .. "_tab", spec.tab) else nil,
		category = if spec.category then text(id .. "_category", spec.category) else nil,
		icon = spec.icon,
		hideInCatalog = spec.hideInCatalog,
		fields = fields :: any,
	})
end

return Rules
