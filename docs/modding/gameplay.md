# Items, bots, and effects

What many mods deal with: items in players' hands, what a click does, projectiles, loose bricks, bots,
damage, sounds, and text on the screen. Each part stands by itself.

## Items in the hotbar

- `character:GiveItem(itemType, count)` puts an item in the first free slot. You can't choose the
  slot. To keep an order, give the items in that order, and take away and give again what comes after a
  new one.
- `character:RemoveItem(itemType, count)` leaves the hands empty when it takes the item they held.
  Follow it with `character:EquipSlot(slot)`. The first slot is `0`.
- Set `maxStackSize` on a weapon to show a count on its slot.
- `Character.DropItem:Intercept` with `ev:Cancel()` keeps players from dropping an item. It also runs for what a dying player drops, with `ev.fromDeath` set.
- `Item.Unwielded` runs when an item is put away, and also when a script takes it away or gives another
  one. If putting it away does something in your mod, ignore it for a moment after you changed the
  hotbar yourself.

## Clicks and weapons

What a click does with a weapon in hand is up to its state machine: a list of states, each with
transitions to others.

- `inputsPressed` asks whether the button is **held at that moment**, not whether it was clicked. A
  slow weapon misses a short click that comes between two shots or while it loads. Players report that as
  "sometimes clicking does nothing". Add a transition to those states that notes the click and fires as
  soon as the weapon can.
- The game's guns don't reload by themselves. With an empty gun, a click does nothing until the player
  presses the reload key. If your players won't know that, add a transition to the first state that does
  what the reload key does when the magazine is at `0`.
- Transitions are tried in order, and the first that fits is taken. Put special cases first.
- A state that should run once for each click needs `inputsReleased` in the transition out of it.

### Decide what a click does

Weapons run on the player's own game, so a click can't wait for your server script to decide. Give the
player a resource that your script sets, and let the state machine look at it. Here, a click uses
what the player looks at, and fires when there is nothing to use:

```luau
--!strict
-- define/define.luau
Content.WeaponResource.Define("my_mod:resources/can_use", {
    displayName = "Can Use",
    playerHas = true,
    playerMax = 1,
    playerStarting = 0,
})
```

The transition goes before the one that fires:

```luau
{
    target = "Use",
    conditions = {
        inputsPressed = { "PrimaryFire" },
        resources = {
            {
                resource = "my_mod:resources/can_use",
                op = ">=",
                value = 1,
                usePlayerValue = true,
            },
        },
    },
}
```

The `Use` state tells the server with
`behaviors = { { type = "TriggerEvent", eventName = "Use" } }`:

```luau
--!strict
-- server/server.luau
local canUse = assert(Content.WeaponResource.Get("my_mod:resources/can_use"))

local function setCanUse(character: Character, can: boolean)
    character:SetResource(canUse, if can then 1 else 0)
end

Weapon.Triggered:Where({ event = "Use" }):Observe(function(ev)
    print(ev.character, "uses it")
end)
```

Call `setCanUse` about 10 times a second, with what a ray from `character.eyePosition` along
`character.aimDirection` hits. A player's game hears of a change a moment late, so check again on the
server when the click arrives.

## Things that fly

- Leave a projectile's `replicationMode` at `"AcceleratedPredictedRPC"`, the default. Each player's game
  flies it by itself, so it looks smooth. With `"ReplicatedActor"` it stutters, and disappears before it
  lands.
- Give each projectile a `directDamageType`, even when `directDamage` is `0`. Without one, the mod
  doesn't load: `It has no direct damage type`.
- The event of `Projectile.Stopped` has `projectileType`, `instigator`, `location`, and `hitEntity`, but
  its `projectile` is `nil`. To know which one landed, keep a list for each thrower and type, and take
  the oldest.
- The game's own impact explosions push what is near, loose bricks and items too. For a throw that
  should land softly, define an explosion that only has a particle and a sound:

```luau
--!strict
-- define/define.luau
Content.Explosion.Define("my_mod:explosions/thud", {
    particleEffect = "base:particles/weapons/shared/bullet_impact_generic",
    soundEffect = "base:sounds/weapons/shared/impact/sharp/heavy/impact_sharp_heavy_ground",
    enableRadialDamage = false,
})
```

- A weapon that fires all the time needs small effects. A full rocket explosion for each shot makes
  players' games lag while the server runs fine.

## Things that lie around

To ship bricks with your mod, save them as a prefab in the game, copy its `.brz` file to
`assets/prefabs/`, and define it:

```luau
--!strict
-- define/define.luau
Content.Prefab.Define("my_mod:prefabs/crate", {
    file = "assets/prefabs/crate.brz",
    displayName = NSLOCTEXT("my_mod", "crate", "Crate"),
    hideFromSpawnMenu = true,
})
```

```luau
--!strict
-- server/server.luau
local crate = assert(Content.Prefab.Get("my_mod:prefabs/crate"))

local function drop(at: Vector3): SpawnedPrefab?
    return crate:Spawn(Transform(at, Quat.FromAxisAngle(Vector3(0, 0, 1), 0)))
end
```

`Prefab:Place` puts a prefab into a grid, where it stays. `Prefab:Spawn` makes it a loose grid that
falls and rolls.

| | `Place` | `Spawn` |
|---|---|---|
| Position | `Vector3i` and an orientation | `Transform`, with any rotation |
| Bricks | `placed.bricks` | `spawned.grid:Bricks()` |
| Nothing fits | skips those bricks, counted in `placed.bricksBlocked` | goes in anyway |

- Loose grids that start inside each other shoot apart, hundreds of units into the air. Look for others
  near the place first, and go higher until there is room.
- Spawn a prefab that has wheels or other entities in it. `Place` is only for prefabs of bricks.
- On uneven ground, place a prefab about 10 units above it. A bump that sticks into a brick blocks
  that brick.
- Loose bricks fall at about 450 units per second squared, and characters at about 400. Use that to
  throw something in an arc.
- `grid.velocity` pushes a loose grid. `grid.frozen = true` holds it still, and `grid.transform` moves
  it.
- To keep something moving, set its velocity and let physics do the rest. Players then see it move
  smoothly, which they don't when it gets a new position every tick.
- Put a limit on what can lie around. Add to a pile that is already there in place of a new one, and
  show its count above it.

### Move a brick without a flicker

A preview that follows the player flickers if it's deleted and placed again. `brick:TryMove(position)`
and `brick:TryMoveAndReorient(position, orientation)` move the same brick. They return `false` when
something is in the way.

## Bots

```luau
--!strict
-- the type check doesn't know Content.BotAI
local AI = assert((Content :: any).BotAI.Get("base:bot_ai/default"))
local UPRIGHT = Quat.FromAxisAngle(Vector3(0, 0, 1), 0)

local function spawnBot(at: Vector3, team: Team?): Character?
    return Game.SpawnBot(Transform(at, UPRIGHT), AI, team)
end

Character.Died:Observe(function(ev)
    local character = ev.character
    if not character or character.player then
        return
    end
    task.delay(1.5, function()
        if character.alive then
            character:Delete()
        end
    end)
end)
```

- For a bot with a look of its own, save a prefab with a **Bot Spawn** brick, and place that. Its
  component also sets the health and the weapon. `BotAI.Attached` tells you which bot came from which
  brick. Fill every slot of the avatar: an empty one, such as the wrists, shows up white.
- In a world with terrain, [the ground is only solid near characters](terrain.md#find-the-ground). A bot
  that starts anywhere else falls through it.
- Don't delete a bot inside `Character.Died` or a damage hook. The game's own bot script still uses it in
  that moment, and logs `UObject has been destroyed`. Wait with `task.delay`.
- `character:Delete()` doesn't run `Character.Died`.
- To follow a player or another bot, use `ai:MoveToCharacter(character)`. It finds its way around things.
- `ai.moveStatus` can say `Moving` while the bot stands in front of something. Check whether it really got
  closer in the last second. If it didn't, have it walk to one side for a moment, then try again.
- If you limit how many bots there are, bring back or remove the ones that got stuck or lost. They still
  count.
- Add a big group one at a time, over several ticks.

## Damage

- `character.health` is read-only. Use `character:Damage(amount, damageType)` and `character:Heal(amount)`.
  `character.maxHealth` can be set.
- `Weapon.Hit:Intercept` can change `ev.damage` before a hit counts. In `Character.Damage`, the number is
  called `ev.amount`.
- Change `ev.damage` rather than setting it to `0` and calling `character:Damage` yourself. The game then
  still counts the hit as the player's own.
- Players in builder mode do no damage with weapons.
- After any wait, check `character.alive`. A blast can take a character away before your next line runs.

## Sounds

`sound:PlayAt(position)` reaches every player, and many of the game's one-shot sounds are just as loud
from the other end of the map. With many players, that is constant noise. Play them for those who are near,
more quietly the farther they are:

```luau
--!strict
local function playNear(sound: Sound, at: Vector3, reach: number)
    for _, player in Game.Players() do
        local character = player.character
        local near = if character then 1 - character.position:Dist(at) / reach else 0
        if near > 0 then
            sound:PlayForPlayer(player, near * near)
        end
    end
end

local brake = Content.OneShotAudio.Get("OBA_Air_Brake")
if brake and brake.sound then
    playNear(brake.sound, Vector3(0, 0, 1000), 450)
end
```

- Also keep a short pause between two of the same sound for one player.
- A sound about one player's own action, such as an error, only needs to play for that player.
- An **Audio Emitter** component loops a sound on a brick, with `volumeMultiplier` and
  `pitchMultiplier` to change it as it plays. Each change is sent to everyone, so change it in steps.

## Text on the screen

`player:DisplayText(id, text, style)` shows a text until you replace or remove it.

```luau
--!strict
local style = DisplayText()
style.anchor = Vector2(0.985, 0.28)
style.pivot = Vector2(1, 0)
style.fontSize = 20
style.lifetime = 0
style.outlineSize = 2
style.background = true
style.backgroundColor = ByteColor(12, 14, 18, 170)
style.backgroundPadding = Vector2(12, 8)

local shown: { [string]: { text: string, at: number } } = {}

local function show(player: Player, id: string, text: string)
    local key = `{player} {id}`
    local last = shown[key]
    if last and last.text == text and os.clock() - last.at < 10 then
        return
    end
    shown[key] = { text = text, at = os.clock() }
    player:DisplayText(`my_mod:{id}`, text, style)
end
```

- Send a text only when it changed, but **send each one again every 10 seconds or so**. A player's game
  can miss one, while joining for example, and a text that is only sent once never comes back.
- Chat covers the left side of the screen, up to the middle with long lines. The kill feed is at the top
  right, and the hotbar and ammo at the bottom. The right side, below the kill feed, is free.
- The background only fits its own text. For one box behind several texts, show a tiny clear text with
  a lot of `backgroundPadding` and a lower `zOrder`.
- `<icon>flag</>` shows an icon, `<color="ff0">...</>` colors text, and `<inputAction>Fire</>` shows the
  key that the player has set for firing.

## Rules for one player

Team rules hold settings such as walk speed, and normally apply to a whole team. The
**Set Player Rule** gate gives a single player their own copy of a rule. A script can place the gate out
of sight and run it. Do that once the world has loaded, not at the top of the script:

```luau
--!strict
local gates: { [string]: any } = {}
local placed = 0

local function gateFor(rule: string, setting: string): any
    local key = `{rule}.{setting}`
    local old = gates[key]
    if old and old.alive then
        return old
    end
    local builder = Builder()
    builder.asset = assert(Content.BrickAsset.Get("B_1x1_Gate_Exec_SetPlayerRuleProperty"))
    builder.visible = false
    builder.indestructible = true
    local brick = assert(builder:Place(Vector3i(placed * 20, 0, -19000), Enum.Orientation.Z_Positive_0))
    placed += 1
    local gate: any = brick.components[1]
    gate.ruleType = rule
    gate.propertyName = setting
    gates[key] = gate
    return gate
end

local function setPlayerRule(character: Character, rule: string, setting: string, value: any)
    local gate = gateFor(rule, setting)
    gate.character = character
    gate.value = value
    gate:Exec()
end
```

This makes a player walk half as fast:

```luau
setPlayerRule(character, "BRGameModeTeamRule_EnhancedBrickadians", "WalkSpeedMultiplier", 0.5)
```

- Sprinting has a setting of its own, `SprintWalkSpeedMultiplier`.
- A gate only uses the last values that it was given in a tick. To change the same setting for several
  players, do one player per tick.
- A player's own rules are gone after they die, so set them again for the new character.
