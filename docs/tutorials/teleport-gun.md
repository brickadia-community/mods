# Make a weapon

This tutorial builds the **Teleport Gun**: a pistol that moves whoever fires it to where the
shot lands. It shows how to make a weapon from a shipped one, how a script hears about a shot,
and how to move a character without putting it inside a wall.

The finished mod is
[`examples/example_teleport_gun`](https://github.com/brickadia-community/mods/tree/main/examples/example_teleport_gun).

## Weapon definitions

Weapons are content, defined in the define stage like gates. A weapon is several definitions
that name each other:

| Definition | What it is |
|---|---|
| `Content.Weapon` | the item a character holds: name, mesh, animations, which state machine and projectile it uses |
| `Content.WeaponStateMachine` | what the weapon does on each input: fire, reload, inspect, and the ammo each needs |
| `Content.Projectile` | the bullet: speed, gravity, damage, the effects where it lands |
| `Content.ItemPickup` | the pickup that gives the weapon to whoever takes it |

The game's own weapons are definitions in its `base` package (`base:weapons/pistol`,
`base:state_machines/pistol`, `base:projectiles/pistol`, `base:pickups/pistol`). Rather than
write all of that, the mod copies the pistol's and changes what it needs.
`Content.<Type>.Copy(from, to, changes)` makes a deep copy under a new id with `changes`
applied.

## 1. Create the mod

[Create a mod](../modding/create-a-mod.md) named `example_teleport_gun`, and set its `name` to
`Example Teleport Gun`. The example the game writes in `define/define.luau` copies the pistol
too, but this mod changes more, so delete it as the page says.

## 2. Add the ids

`define/define.luau` starts with the text helper and the ids. Each one starts with the mod's
id:

```luau
--!strict

local function text(key: string, source: string)
    return NSLOCTEXT("example_teleport_gun", key, source)
end

local GUN = "example_teleport_gun:teleport_gun"
local STATE_MACHINE = "example_teleport_gun:state_machines/teleport_gun"
local PROJECTILE = "example_teleport_gun:projectiles/teleport_gun"
local PICKUP = "example_teleport_gun:pickups/teleport_gun"
```

## 3. Copy the projectile

The pistol's bullet drops a little and has some spread, so it doesn't fly in a perfect
straight line. The server works out where the shot lands by tracing a straight line (step
6), so the copy turns gravity off. It also deals no damage:

```luau
Content.Projectile.Copy("base:projectiles/pistol", PROJECTILE, {
    displayName = text("projectile", "Teleport Gun"),
    summary = text("projectile_summary", "Used by: Teleport Gun"),
    gravityScale = 0,
    directDamage = 0,
    headshotDamage = 0,
})
```

## 4. Copy the state machine

The state machine decides what each input does. The pistol's is long (fire, last bullet, dry
fire, reload, inspect), and this gun needs all of it, minus the spread. `Copy` returns the new
definition's table, which can be changed in place: each state's behaviors are a list, and the
ones of type `FireProjectile` fire the shots.

```luau
local machine = Content.WeaponStateMachine.Copy("base:state_machines/pistol", STATE_MACHINE)
for _, state in machine.states or {} do
    for _, behavior in state.behaviors or {} do
        if behavior.type == "FireProjectile" then
            behavior.spreadConeAngle = 0
        end
    end
end
```

To see a shipped definition's fields, read `Content.WeaponStateMachine.Get(id)` in the
define stage, or look the type up in `BrickadiaContent.d.luau` (see
[The game's API docs](../modding/api-docs.md)).

## 5. Copy the weapon and pickup

The weapon copies the pistol's mesh and animations, and points at the new state machine and
projectile. `meshColors` gives it its own colors (hex RGBA, one per color slot of the mesh):

```luau
Content.Weapon.Copy("base:weapons/pistol", GUN, {
    displayName = text("teleport_gun", "Teleport Gun"),
    summary = text("teleport_gun_summary", "Teleports you to wherever the shot lands."),
    stateMachine = STATE_MACHINE,
    defaultProjectile = PROJECTILE,
    meshColors = { "7b3fbf66", "5a2d8c66", "c9a3f066" },
})

Content.ItemPickup.Copy("base:pickups/pistol", PICKUP, {
    item = GUN,
    meshColors = { "7b3fbf66", "5a2d8c66", "c9a3f0a1" },
})
```

The gun uses the pistol's ammo, so it reloads from a character's light ammo like the pistol.

## 6. Pick a hook

The server stage starts by finding the weapon type:

```luau
--!strict

local Gun = assert(Content.Weapon.Get("example_teleport_gun:teleport_gun"))
```

A weapon type has three hooks for shots:

| Hook | When |
|---|---|
| `Fired` | a weapon fired a shot. The event has the shot's `start` and `direction`. |
| `Hit` | a weapon hit is about to deal damage. The event has the `location`. |
| `Projectile.Stopped` | a projectile the server simulates stopped. The event has the `location` and the surface `normal`. |

None of them gives the landing point of every shot a player fires. A player's shot is
simulated on their own client, so the server doesn't follow the bullet. `Hit` only fires for
hits that deal damage, and this gun deals none, so it says nothing about walls and floors.
`Projectile.Stopped` fires for shots the server simulates, such as bots' shots. The API docs
say the same of `Projectile.Hit`: player-fired hits arrive in `Weapon.Hit` instead.

So the mod uses `Fired`, and traces the shot's line on the server with `Game.Raycast`. The
bullet flies in a straight line (step 3), so the trace lands where the bullet does. This
works the same for players and bots.

Some numbers the script needs. Distances are in units, and 10 units make a stud:

```luau
-- The shot's speed and lifetime, from base:projectiles/pistol: it flies
-- 11,000 units a second for 2.5 seconds (10 units = 1 stud).
local SPEED = 11000
local RANGE = SPEED * 2.5

-- A character's collision capsule at scale 1, measured in game, and a little
-- room to spare.
local RADIUS = 16
local HALF_HEIGHT = 26
local MARGIN = 4
```

A character is a capsule about 26 units from its center to its feet and 16 units around. The
API has no call that returns the capsule, so these numbers are measured: a character standing
on the ground has its `position` 25 units up, and traces at it hit about 14 units from its
center.

## 7. Trace to the target

`Game.Raycast(origin, direction, maxDistance, channel, targets)` returns the first thing on a
line, with its `position`, surface `normal` and `distance`. `targets` picks what it can hit;
these `Enum.TraceTarget` values add together:

```luau
local WORLD = Enum.TraceTarget.Brick
    + Enum.TraceTarget.PhysicsBody
    + Enum.TraceTarget.WorldDynamic
    + Enum.TraceTarget.WorldStatic
local CHARACTERS = Enum.TraceTarget.Player1
    + Enum.TraceTarget.Player2
    + Enum.TraceTarget.Player3
    + Enum.TraceTarget.Player4
local NEAR = 60
```

The trace starts at the shooter's eye, inside their own capsule, so a trace that can hit
characters hits the shooter first. The script traces the first `NEAR` units without
characters, then the rest with them:

```luau
local function landing(start: Vector3, direction: Vector3, scale: number): (TraceHit?, number)
    local near = NEAR * scale
    local hit = Game.Raycast(start, direction, near, nil, WORLD)
    if hit then
        return hit, hit.distance
    end
    hit = Game.Raycast(start + direction * near, direction, RANGE - near, nil, WORLD + CHARACTERS)
    return hit, if hit then near + hit.distance else 0
end
```

`scale` is the shooter's size (`character.scale`, 1 by default), since a bigger character has
a bigger capsule.

## 8. Pick a landing spot

Teleporting the character to the exact hit point would put half of it inside the wall or the
floor. Instead the script moves out from the surface along its normal, far enough for the
capsule. The capsule reaches `RADIUS` sideways and `HALF_HEIGHT` up and down, so the distance
depends on how steep the surface is: on a floor (normal straight up) the center goes
`HALF_HEIGHT` up, on a wall `RADIUS` out.

Before using a spot, the script checks the space is empty. `Game.OverlapBox(center, extent,
channel, targets)` lists everything touching a box; the shooter's own capsule doesn't count:

```luau
local function isFree(position: Vector3, character: Character, scale: number): boolean
    local extent = Vector3(RADIUS, RADIUS, HALF_HEIGHT) * scale
    for _, overlap in Game.OverlapBox(position, extent, nil, WORLD + CHARACTERS) do
        if overlap.entity ~= character then
            return false
        end
    end
    return true
end
```

A shot that hits a wall near the ground gives a spot whose capsule reaches into the floor.
A short trace down finds the floor and lifts the spot above it:

```luau
local function standUp(position: Vector3, scale: number): Vector3
    local clearance = (HALF_HEIGHT + MARGIN) * scale
    local floor = Game.Raycast(position, Vector3(0, 0, -1), clearance, nil, WORLD)
    if floor then
        return Vector3(position.x, position.y, floor.position.z + clearance)
    end
    return position
end
```

Putting it together: when the first spot is blocked (a corner, a low ceiling, another
player), the script steps back along the shot a few times. With no free spot it gives up:

```luau
local function destination(hit: TraceHit, direction: Vector3, character: Character): Vector3?
    local scale = character.scale
    local normal = hit.normal
    local reach = RADIUS + (HALF_HEIGHT - RADIUS) * math.abs(normal.z)
    local center = hit.position + normal * ((reach + MARGIN) * scale)
    for step = 0, 5 do
        local position = standUp(center - direction * (step * RADIUS * scale), scale)
        if isFree(position, character, scale) then
            return position
        end
    end
    return nil
end
```

## 9. Teleport the character

Setting a character's `transform` teleports it. Keeping its `rotation` keeps it facing the
same way, and setting `velocity` to zero stops a fall from carrying on after the jump:

```luau
local function teleport(character: Character, position: Vector3)
    if not character.alive or character.dead then
        return
    end
    character.transform = Transform(position, character.transform.rotation)
    character.velocity = Vector3(0, 0, 0)
end
```

The check at the top matters because the teleport happens a moment later (next step), and the
character may have died or left by then.

## 10. Handle `Fired`

The `Fired` hook ties it together. `ev.character` is the character holding the weapon; it is
nil when no character fired it.

The event also has the shot's `start` and `direction`, but the API docs don't say the server
works them out, and a player's shot is simulated on their own client. A modified client could
send a `start` across the map, and the gun would teleport its player there. So the trace
starts at `character.eyePosition`, the eye as the server sees it, and `Normalized()` makes the
direction one unit long, so a longer one can't stretch the range. The direction is the
player's aim, which is theirs to pick anyway.

`task.delay` waits until the bullet would arrive, so the shooter moves when the shot lands
instead of before:

```luau
Gun.Fired:Observe(function(ev)
    local character = ev.character
    if not character then
        return
    end
    local direction = ev.direction:Normalized()
    local hit, distance = landing(character.eyePosition, direction, character.scale)
    if not hit then
        return
    end
    local position = destination(hit, direction, character)
    if not position then
        if character.player then
            character.player:Message("No room to teleport there.")
        end
        return
    end
    task.delay(distance / SPEED, teleport, character, position)
end)
```

`Fired` is a notification: its handlers can only `Observe`, not stop the shot. A shot that
hits nothing within range doesn't teleport.

## 11. Try it

1. Add `example_teleport_gun` to your world (see [Worlds and mods](../modding/worlds.md)),
   then load the world. To run the finished mod instead, copy `examples/example_teleport_gun`
   over yours (see [Install an example](README.md#install-an-example)).
2. Give yourself the gun. It is a weapon like the shipped ones, so an item spawner set to the
   Teleport Gun pickup works, and so does Lua:
   `character:GiveItem(Content.Weapon.Get("example_teleport_gun:teleport_gun"))`.
3. Shoot a floor, a wall, the top of a tower.

## Try it from chat

With the Execute Lua permission ([Intro to Brickadia Luau](intro-luau.md)) you can check the
gun from chat. Its content id finds the weapon type, which prints as
`WeaponType: example_teleport_gun-teleport_gun`:

```text
$ Content.Weapon.Get("example_teleport_gun:teleport_gun")
```

Give it to yourself, then see what you hold:

```text
$ ctx.me:GiveItem(Content.Weapon.Get("example_teleport_gun:teleport_gun"))
$ ctx.me.heldItem
```

Where a shot would hit a brick, traced the way the mod does, from your eye along your aim. It
prints nil when no brick is in range:

```text
$ local hit = Game.Raycast(ctx.me.eyePosition, ctx.me.aimDirection, 27500, nil, Enum.TraceTarget.Brick) return hit and hit.position
```

## Landing spots

Where the shooter ends up:

- after a shot at the ground, 28 units from the hit point, at standing height;
- after a shot at a wall, 20 units from the wall, on the shooter's side;
- after a shot at another character, 20 to 38 units from the hit point, and up to 100 units
  when the first spot is taken and the script steps back.

## Limits

- The trace starts at the eye as the server sees it, which trails a moving player's own view
  by about their ping, and the bullet leaves the gun's muzzle. On shots at another
  character, the bullet stops a median of 6 units from the traced point. A shot that skims
  along the ground at a shallow angle can land tens of studs away from it, since a small height
  difference moves the point where a shallow line meets the ground a long way.
- The trace is taken when the shot is fired. A target that moves while the bullet flies can
  leave the bullet landing somewhere else.
- The capsule size is measured, not read from the game. A mod that changes how characters
  collide would need other numbers.
