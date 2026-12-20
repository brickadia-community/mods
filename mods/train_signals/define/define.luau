--!strict
-- The Rail Signal and Chain Signal gates, through lib_helpers' gate definer, the Station
-- and Train Controller gates, which also have exec outputs, and the Train Settings rule,
-- from settings_rule.luau.

local Gates = require("@lib_helpers/define/gates")
local Spec = require("@lib_helpers/define/spec")
local Texts = require("./texts")

Gates.define("train_signals", require("./gate_specs"))

local function text(key: string, source: string)
	return NSLOCTEXT("train_signals", key, source)
end

-- The Station and Train Controller ----------------------------------------------------------
-- Fields as lib_helpers' definer makes them, with exec ports among them. Neither gate is
-- pure: the server pulses their exec outputs and reads their exec inputs.

for _, g in require("./train_specs") :: { any } do
	local id: string = g.id
	local fields: { any } = {}
	local optional: { [string]: boolean } = {}
	for _, entry in g.ports do
		if entry.exec then
			if entry.optional then
				optional[entry.exec] = true
			end
			local key = id .. "_" .. string.lower(entry.exec)
			table.insert(fields, {
				name = entry.exec,
				type = "exec",
				wire = if entry.input then "input" else "output",
				displayName = text(key, Spec.label(entry.exec)),
				tooltip = text(key .. "_tip", entry.tip),
			})
			continue
		end
		local p = Spec.port(entry)
		if p.optional then
			optional[p.name] = true
		end
		local key = id .. "_" .. string.lower(p.name)
		local f: { [string]: any } = {
			name = p.name,
			type = Spec.KINDS[p.kind],
			wire = if p.output then "output" else "input",
			displayName = text(key, p.display),
			default = p.default,
		}
		if p.output then
			f.saved = false
		end
		if p.tooltip then
			f.tooltip = text(key .. "_tip", p.tooltip)
		end
		for k, v in p.extra or {} do
			f[k] = v
		end
		table.insert(fields, f)
	end
	if id == "train_controller" then
		-- the own speeds of the train's followers while the mod slows them, saved with the
		-- world so they come back when it loads (server/speed.luau)
		table.insert(fields, {
			name = "OwnSpeeds",
			type = "string",
			default = "",
			visible = false,
			editable = false,
		})
	end
	local displayName = text(id, g.name)
	local category =
		text("category_" .. string.lower((string.gsub(g.category, "[^%w]+", "_"))), g.category)
	local searchTags = text(id .. "_tags", g.tags)
	Content.Component.Define("train_signals:" .. id, {
		displayName = displayName,
		summary = text(id .. "_summary", g.summary),
		category = category,
		searchTags = searchTags,
		icon = "Component_Gate",
		-- made for its gate brick, so not in the component list
		playerSpawnable = false,
		fields = fields,
	})
	Gates.brick("train_signals:" .. id .. "_gate", {
		components = { "train_signals:" .. id },
		fields = fields,
		optional = optional,
		icon = "base:brick_icons/" .. g.icon,
		displayName = displayName,
		category = category,
		searchTags = searchTags,
	})
end

-- The tools ------------------------------------------------------------------------------
-- Two tools players hold: the Rail Block Color Tool colors rails by block
-- (server/color_tool.luau), and the Rail Signal Tool places signals at rail mounts
-- (server/signal_tool.luau). Each copies the pistol, with infinite ammo and its own colors
-- and icon, and without damage: its shots still show, but hurt nobody and break no bricks.
-- The server finds the rail mount with its own trace when a shot is fired.

-- copies of the pistol's explosions and projectiles that do no damage, by the id copied
local harmless: { [string]: string } = {}
local explosions = 0

local function harmlessExplosion(id: string?): string?
	if id == nil then
		return nil
	end
	if harmless[id] == nil then
		explosions += 1
		local to = `train_signals:explosions/harmless_{explosions}`
		local copy = Content.Explosion.Copy(id, to, {
			enableRadialDamage = false,
			brickDestructionRadiusScale = 0,
		}) :: any
		copy.projectile = nil
		harmless[id] = to
	end
	return harmless[id]
end

local projectiles = 0
local harmlessProjectiles: { [string]: string } = {}

local function harmlessProjectile(id: string?): string?
	if id == nil then
		return nil
	end
	if harmlessProjectiles[id] == nil then
		projectiles += 1
		local to = `train_signals:projectiles/harmless_{projectiles}`
		local copy = Content.Projectile.Copy(id, to) :: any
		copy.bounceExplosion = harmlessExplosion(copy.bounceExplosion)
		copy.impactExplosion = harmlessExplosion(copy.impactExplosion)
		copy.directHitExplosion = harmlessExplosion(copy.directHitExplosion)
		harmlessProjectiles[id] = to
	end
	return harmlessProjectiles[id]
end

local function deepCopy(v: any): any
	if type(v) ~= "table" then
		return v
	end
	local out = {}
	for k, x in v do
		out[k] = deepCopy(x)
	end
	return out
end

-- A tool from the pistol: weapon id, with its state machine and pickup under the same
-- name, and texts under key. edit(machine), optional, changes the copied state machine
-- before its shots are made harmless. The pistol's meshes have three color slots, which
-- the pistol fills with a mid, a dark, and a light gray; colors and pickupColors replace
-- them.
-- the tools' own copies of the pistol's weapon resources (its magazine and ammo), with a
-- weapon supply that never runs out, so the magazine never empties; by the id copied
local infinite: { [string]: string } = {}

local function infiniteResource(id: string): string
	if infinite[id] == nil then
		local name = string.gsub(id, "[^%w]+", "_")
		local to = `train_signals:weapon_resources/infinite_{name}`
		Content.WeaponResource.Copy(id, to, { resourceUsageOverride = "InfiniteWeaponSupply" })
		infinite[id] = to
	end
	return infinite[id]
end

-- Points every reference to a copied resource in t, at any depth, at its copy.
local function useResources(t: any, map: { [string]: string }, seen: { [any]: boolean })
	if seen[t] then
		return
	end
	seen[t] = true
	for k, v in t do
		if type(v) == "string" and map[v] then
			t[k] = map[v]
		elseif type(v) == "table" then
			useResources(v, map, seen)
		end
	end
end

local function pistolTool(
	id: string,
	key: string,
	texts: { [string]: string },
	icon: string,
	colors: { string },
	pickupColors: { string },
	edit: ((any) -> ())?
)
	local name = string.match(id, ":(.+)$") :: string
	local machineId = `train_signals:state_machines/{name}`
	local machine = Content.WeaponStateMachine.Copy("base:state_machines/pistol", machineId) :: any
	if edit then
		edit(machine)
	end
	local map: { [string]: string } = {}
	for _, slot in machine.resources or {} do
		if slot.resource then
			map[slot.resource] = infiniteResource(slot.resource)
		end
	end
	useResources(machine, map, {})
	for _, state in machine.states or {} do
		for _, behavior in state.behaviors or {} do
			if behavior.type == "FireHitscan" then
				behavior.directDamage = 0
				behavior.headshotDamage = 0
				behavior.hitExplosion = harmlessExplosion(behavior.hitExplosion)
				behavior.headshotExplosion = harmlessExplosion(behavior.headshotExplosion)
				behavior.missExplosion = harmlessExplosion(behavior.missExplosion)
			elseif behavior.type == "FireProjectile" then
				behavior.overrideProjectile = harmlessProjectile(behavior.overrideProjectile)
			end
		end
	end
	local weapon = Content.Weapon.Copy("base:weapons/pistol", id, {
		displayName = text(key, texts.name),
		category = text(key .. "_category", texts.category),
		summary = text(key .. "_summary", texts.summary),
		hudIcon = icon,
		stateMachine = machineId,
		infiniteAmmo = true,
		meshColors = colors,
	}) :: any
	weapon.defaultExplosion = harmlessExplosion(weapon.defaultExplosion)
	weapon.secondaryExplosion = harmlessExplosion(weapon.secondaryExplosion)
	weapon.defaultProjectile = harmlessProjectile(weapon.defaultProjectile)
	weapon.secondaryProjectile = harmlessProjectile(weapon.secondaryProjectile)
	-- a pickup, so item spawners can hand the tool out
	Content.ItemPickup.Copy("base:pickups/pistol", `train_signals:pickups/{name}`, {
		item = id,
		meshColors = pickupColors,
	})
end

-- blue, dark blue, and gold, with the pistol's alpha per slot
pistolTool(
	"train_signals:rail_block_color_tool",
	"rail_block_color_tool",
	Texts.colorTool,
	"base:brick_icons/hammer",
	{ "2f6fbf66", "1f4f8c66", "e6b83066" },
	{ "2f6fbf66", "1f4f8c66", "e6b830a1" }
)

-- The Rail Signal Tool's shots raise Weapon.Triggered: event "primary" for a shot, and
-- "secondary" for a right click, which fires the same shot from a state of its own.
local SHOT_STATES = { Fire = true, FireLastBullet = true }
local function signalMachine(machine)
	local states = machine.states :: { any }
	local alt
	for _, state in states do
		if SHOT_STATES[state.name] then
			state.behaviors = state.behaviors or {}
			table.insert(state.behaviors, { type = "TriggerEvent", eventName = "primary" })
			if state.name == "Fire" then
				alt = deepCopy(state)
			end
		end
	end
	assert(alt, "the pistol has no Fire state")
	alt.name = "AltFire"
	for _, behavior in alt.behaviors do
		if behavior.type == "TriggerEvent" then
			behavior.eventName = "secondary"
		end
	end
	alt.transitions = {
		{
			target = "Main",
			conditions = {
				inputsReleased = { "SecondaryFire" },
				time = { op = ">=", value = 0.135 },
			},
		},
	}
	table.insert(states, alt)
	for _, state in states do
		if state.name == "Main" or state.name == "MainEmpty" then
			state.transitions = state.transitions or {}
			table.insert(state.transitions, {
				target = "AltFire",
				conditions = { inputsPressed = { "SecondaryFire" } },
			})
		end
	end
end

-- signal green, dark green, and white, with the pistol's alpha per slot
pistolTool(
	"train_signals:rail_signal_tool",
	"rail_signal_tool",
	Texts.signalTool,
	"base:brick_icons/traffic-light",
	{ "2f8f4f66", "1f5f3366", "f2f2f266" },
	{ "2f8f4f66", "1f5f3366", "f2f2f2a1" },
	signalMachine
)

-- The signal prefabs the Rail Signal Tool places, without their rail mount: the tool lines
-- them up with a real one. Made from the prefabs built in game; see signal_prefabs.luau.
for _, kind in { "rail_signal", "chain_signal" } do
	Content.Prefab.Define(`train_signals:prefabs/{kind}`, {
		file = `assets/prefabs/{kind}.brz`,
		displayName = text(`prefab_{kind}`, Texts.prefabs[kind]),
		hideFromSpawnMenu = true,
	})
end

-- The Train Settings rule -----------------------------------------------------------------

require("@lib_helpers/define/rules").define("train_signals", "settings", require("./settings_rule"))

-- The /trains chat command -----------------------------------------------------------------

require("./guide")
