--!strict

local function text(key: string, source: string)
	return NSLOCTEXT("example_teleport_gun", key, source)
end

local GUN = "example_teleport_gun:teleport_gun"
local STATE_MACHINE = "example_teleport_gun:state_machines/teleport_gun"
local PROJECTILE = "example_teleport_gun:projectiles/teleport_gun"
local PICKUP = "example_teleport_gun:pickups/teleport_gun"

-- The shot: the pistol's bullet with no gravity and no damage, so it flies in
-- a straight line and the server can trace the same line (server/server.luau).
Content.Projectile.Copy("base:projectiles/pistol", PROJECTILE, {
	displayName = text("projectile", "Teleport Gun"),
	summary = text("projectile_summary", "Used by: Teleport Gun"),
	gravityScale = 0,
	directDamage = 0,
	headshotDamage = 0,
})

-- What the gun does on each input: the pistol's states, without spread.
local machine = Content.WeaponStateMachine.Copy("base:state_machines/pistol", STATE_MACHINE)
for _, state in machine.states or {} do
	for _, behavior in state.behaviors or {} do
		if behavior.type == "FireProjectile" then
			behavior.spreadConeAngle = 0
		end
	end
end

-- The item players hold: the pistol's mesh and animations, in purple.
Content.Weapon.Copy("base:weapons/pistol", GUN, {
	displayName = text("teleport_gun", "Teleport Gun"),
	summary = text("teleport_gun_summary", "Teleports you to wherever the shot lands."),
	stateMachine = STATE_MACHINE,
	defaultProjectile = PROJECTILE,
	meshColors = { "7b3fbf66", "5a2d8c66", "c9a3f066" },
})

-- A pickup, so item spawners can hand the gun out.
Content.ItemPickup.Copy("base:pickups/pistol", PICKUP, {
	item = GUN,
	meshColors = { "7b3fbf66", "5a2d8c66", "c9a3f0a1" },
})
