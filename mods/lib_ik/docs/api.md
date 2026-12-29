# Lua API

Add `lib_ik` to your mod's dependencies first (see
[Use other mods](https://mods.brickadia.dev/modding/dependencies.html)).

```luau
--!strict
local Pack = require("@lib_ik/server/pack")
local Shape = require("@lib_ik/server/shape")

-- a walker with 4 legs, facing 90 degrees
local walker = Pack.add(Vector3(0, 0, 100), 90, Shape.small)
if walker then
    walker.goal = Vector3(2000, 0, 100)
end
```

## Spawn and find walkers

- `Pack.add(point, yaw, kind)` spawns a walker on the ground at `point`, facing `yaw` degrees. `kind` is `Shape.walker`
  (6 legs, the default), `Shape.small` (4 legs), `Shape.biped` (2 legs), or
  [your own](#add-your-own-walker). It returns nil if there is no ground, or if the world already has 24 walkers,
  including the ones players placed. It waits a moment for the walker's gates, so call it from a task.
- `Pack.all()` returns a list of every walker, including the ones players placed.
- `Pack.clear()` deletes every walker, including the ones from players and other mods.
- `walker:alive()` returns whether the walker still exists.
- `walker:delete()` deletes it.
- `walker.gate` is its IK Controller, and `walker.legs[1].gate` is the IK Leg gate of its first leg.

## Move a walker

Players come first. The walker ignores `goal` and `order` while a movement input of its gate isn't 0, and once someone
drives it, until they get up.

Set these fields at any time:

| Field | What it does |
|---|---|
| `goal` | A point to walk to. The walker goes around things in its way, and gets as close as it can. |
| `face` | A point to look at after it arrives. |
| `sidle` | `true` makes it look at `face` on the way too, so it walks sideways and backward instead of turning. |
| `grounded` | `true` keeps its body upright and off walls. In a narrow place it puts its feet on the walls instead. |
| `order` | Drives it directly: `{ ahead = 1, aside = 0, turn = 0 }`, each from -1 to 1. `aside` and `turn` go right. Replaces `goal` until you set it to nil. |
| `sprint` | `true` makes it 1.6 times as fast. |
| `crouch` | How far it crouches, as a share of its height. 0.4 is the usual crouch, and `1 - walker:lowest()` is the most that keeps it off the ground. Below 0 it stands taller. |
| `pitch` | How far its nose points up, in degrees, between `minPitch` and `maxPitch` (-25 and 25 by default). |
| `climbs` | `false` keeps it on the ground and slopes. |
| `stride` | Multiplies the length of its steps, from 0.5 to 10. Above 2, the steps grow up to the reach of the legs. |
| `together` | The most legs that step at the same time. 0 uses half of them. |
| `stepped` | A function to call each time a foot comes down from a step or a jump. It gets the number of the leg. |

On a walker with an IK Controller, the gate's settings set `climbs` (**Can Climb**), `stride` (**Step Length**), and
`together` (**Legs at Once**). While a player crouches, **Crouch Height** sets `crouch`.

These functions do one move:

- `walker:jump(share, power, straight)` jumps away from the surface it stands on, in the direction it is told to go.
  `share`, from 0 to 1, makes the jump up to 4 times as high, and `power` multiplies the height. Set `straight` to jump
  straight up. It returns false if the walker is already in the air or has nowhere to land.
- `walker:leap(point, high)` crouches, then leaps to the ground at `point`. `high` is the height of the leap in units,
  above the higher end.
- `walker:reach(leg, point, quick)` moves a foot to `point` and holds it there, for a stomp or a grab. A higher `quick`
  is faster. Leave out `point` to let go.
- `walker:lose(leg)` removes a leg and returns its two grids, for you to blow up or delete. The walker goes on with the
  legs it has left.

## Add your own walker

Build it with the gates, save it as a prefab, and define the prefab in your mod. `Shape.measure` works out the speed,
steps, and height from the leg lengths and the hip positions:

```luau
local HIPS = { Vector3(30, 20, 8), Vector3(-30, 20, 8), Vector3(30, -20, 8), Vector3(-30, -20, 8) }
local spider = Shape.measure(60, 90, HIPS, "my_mod:prefabs/spider")

local walker = Pack.add(Vector3(0, 0, 100), 0, spider)
```

The first two numbers are the lengths of the upper and lower half of a leg, and the positions are relative to the body.
You can change the fields of the result before you use it, such as `speed`, `turn`, or `ride` (the height of the body).

### Without gates

A script can also run a walker that has no gates. Set `wired = false` in its kind and use Ball Joints (Rigid) for every
joint. Its prefab needs these physics objects, in this order:

1. A carrier: one hidden brick with a joint. The script moves this one.
2. The body, attached to the carrier's joint. Its first joints are the hips, in the order of `legs` in the kind.
3. The upper and lower half of each leg, attached so that they point to the front of the walker.
4. Anything else attached to the body, such as a turret. `walker.extras[1].joint` is the joint of the first one, and
   `walker.extras[1].grid` is its bricks. Turn it with the joint's `targetRotation`.

## Arms

`Pack.addArm(point, yaw, prefab)` spawns an arm at `point`, facing `yaw` degrees. The default prefab is the IK Arm, and
`"lib_ik:prefabs/arm_rigid"` is the rigid one. Its base doesn't move until you set `arm.base.frozen` to `false`. The
function returns nil if that didn't work. It waits a moment for the arm's gate, so call it from a task.

```luau
local arm = Pack.addArm(Vector3(0, 0, 200), 0)
if arm then
    arm.goal = Vector3(60, 20, 180)
    arm.normal = Vector3(0, 0, 1)
end
```

- `Pack.arms()` returns a list of every arm, including the ones players built.
- `Pack.arm(joints)` runs an arm that has no gate. `joints` is a list of its ball joint components: the shoulder, the
  elbow, and the wrist if it has one. Call it while the joints aren't turned.
- `arm:alive()` returns whether the arm is still in one piece.
- `arm:delete()` deletes the parts that its joints hold, or the whole prefab if `Pack.addArm` made it.
- `arm:hand()` returns where the end of the hand is, and which way it points.
- `arm.gate` is its IK Arm gate, or nil.

These fields replace the setting of the gate until you set them to nil:

| Field | What it does |
|---|---|
| `goal` | Where the hand goes. |
| `normal` | The direction that the surface at the goal faces. |
| `relative` | `true` measures `goal` and `normal` from the shoulder. |
| `elbow` | Which way the elbow points. |
| `gap` | How far from the goal the hand stops, in units. |
| `threshold` | How close to the goal counts as reached, in units. |
| `speed` | Multiplies how fast the hand moves. |

`arm.reached` is `true` while the hand is at the goal, and `arm.away` is how far it still has to go.

## Terrain

In a world with terrain, the ground only exists near players, so keep walkers close to them.
