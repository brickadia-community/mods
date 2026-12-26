# Inverse Kinematics Library

Share code: `v5v-b5d-69s`.
View [In-Game](steam://run/2199420//?galleryMod=v5v-b5d-69s) or in the [Gallery](https://brickadia.com/gallery/v5v-b5d-69s).

Build walking robots and vehicles with logic gates. Walkers can climb walls and ceilings, jump, strafe, and aim with
the mouse. The library (`lib_ik`) comes with prefabs to drive, take apart, or build on, and other mods can use it
through the [Lua API](api.md).

It needs [lib_helpers](../../lib_helpers/docs/README.md), which the game loads with it.

## Quick start

1. Open the catalog and place one of the prefabs under **IK**.
2. Sit in its chair.
3. Walk with WASD, and turn with the mouse.

| Prefab | Body |
|---|---|
| IK Walker - 6 Legs | The largest one, with long legs |
| IK Walker - 4 Legs | 4 by 4 studs, with shorter legs |
| IK Walker - 2 Legs | 4 by 4 studs, and stands upright |

Each one also has a **(Rigid)** version. The normal version uses Ball Joints (Servo), which give a little when something
pushes a leg. The rigid version uses Ball Joints (Rigid), which don't.

## Controls

The chair's **Seat Mode** sets how the walker steers. The prefabs use Air.

| Input | Air | Ground |
|---|---|---|
| W and S | Walk forward and back | Walk forward and back |
| A and D | Strafe | Turn |
| Mouse | Turn and pitch the walker | Look around |
| Space | Jump on release | Jump on release |
| Fly Down | Crouch | Crouch |
| Walk | Sprint | Sprint |

Hold Space longer for a higher jump. Hold a direction while you jump to leap that way.

To climb, walk into a wall. Walkers also go around edges, such as over the top of a wall and down the other side. A
jump goes away from the surface: outward from a wall, and down from a ceiling.

To put a walker on a wall or ceiling, hold it close with the Manipulator and let go. It grabs the surface its belly
faces, or the closest one.

## Gates

Both gates are in the catalog under **IK**. Inputs and outputs marked "menu" are settings that you can also
wire from the gate's wire menu.

If a walker or a leg doesn't work, red text above its gate says why. The text is a Text Display wired to the gate's
**Error** output, and you can remove it.

### IK Controller

Controls the physics object it is placed on.

| Port | Type | What it does |
|---|---|---|
| Forward | number | Walks forward at 1 and backward at -1. |
| Strafe | number | Walks right at 1 and left at -1. |
| Turn | number | Turns right at 1 and left at -1. |
| Mouse Turn | number | Turns with the mouse. Wire it to Input Yaw of a Seat Control Splitter. |
| Mouse Pitch | number | Pitches with the mouse. Wire it to Input Pitch of a Seat Control Splitter. |
| Jump / Crouch | number | Jumps when it goes from 1 to 0, and crouches at -1. |
| Sprint | boolean | Sprints while on. |
| Enabled (menu) | boolean | Turn it off to build on the walker. The joints go back to how the legs were attached. |
| Speed (menu) | number | Multiplies the walking speed. |
| Jump Power (menu) | number | Multiplies the jump height. |
| Body Offset (menu) | vector | Moves the body over its feet, in units: X to the front, Y to the right, and Z up. |
| Step Length (menu) | number | Multiplies the length of each step, up to the reach of the legs. |
| Legs at Once (menu) | integer | The most legs that step at the same time. 0 (the default) uses half of them. Fewer can slow the walker down. |
| Keep Pitch (menu) | boolean | Keeps the pitch when the mouse stops. When off, the walker levels out again. |
| Min Pitch, Max Pitch (menu) | number | How far the mouse can pitch the walker, in degrees. The defaults are -25 and 25. |
| Can Jump, Can Crouch (menu) | boolean | Turn these off to disable jumping or crouching. |
| Can Leap (menu) | boolean | When off, jumps always go straight up. |
| Can Climb (menu) | boolean | When off, the walker stays on the ground and on slopes of up to 60 degrees, and falls off ledges. |
| Fix Leg Collision (menu) | boolean | Toggle to stop the legs from bumping into the ground. This setting will uncheck itself after applying. |
| Legs (out) | component | Wire into the IK Controller input of every IK Leg gate. |
| Error (out, menu) | text | Why the walker can't walk, or empty. |

You don't need a chair. Any gates that output numbers can drive a walker.

### IK Leg

Controls one leg. Each leg needs its own gate.

| Port | Type | What it does |
|---|---|---|
| IK Controller | component | Wire it to Legs of the IK Controller. |
| Hip Joint Target Rotation (out) | rotator | Wire into Target Rotation of the hip joint. |
| Knee Joint Target Rotation (out) | rotator | Wire into Target Rotation of the knee joint. |
| Foot Offset (menu) | vector | Moves where the foot stands, in units: X to the front of the walker, Y to the right, and Z up. |
| Foot Distance (menu) | number | Multiplies how far from the hip the foot stands, up to the reach of the leg. |
| Step Height (menu) | number | Multiplies how high the foot lifts in a step. |
| Step Group (menu) | integer | Legs in the same group, 1 or 2, step together. 0 (the default) picks a group for you. |
| Standing (out, menu) | boolean | Whether the foot stands on something. |
| Error (out, menu) | text | What the leg is missing, or empty. |

## Change a prefab

Turn off **Enabled** on the IK Controller, change the bricks or the legs, and turn it back on. The gates measure the
walker again, so longer legs work without any setup.

You can also take a leg off while the walker is on. It walks on with the legs it has left, and uses the leg again once
you attach it. With fewer than two complete legs, it stops walking.

## Build a walker from nothing

1. Place a physics object for the body. Put an IK Controller on it, and turn off **Enabled**.
2. Add a chair and a Seat Control Splitter, and wire them like in a prefab. The front of the walker is where the chair
   faces. Without a chair, it is straight ahead when the controller's inputs are on the left.
3. For each leg, put a Ball Joint (Servo) or Ball Joint (Rigid) on the side of the body, sticking out. This is the hip.
4. Build the upper half of the leg as a separate physics object: a stud cube, a pole, and another ball joint at the end
   that points along the pole. This is the knee.
5. Build the lower half as another physics object: a stud cube and a pole.
6. Put a Socket on the end of each stud cube, and attach the Sockets to the hip and the knee. The game removes a Socket
   once its joint is attached.
7. Put an IK Leg gate on the body for each leg. Wire it to the IK Controller and to both joints.
8. Toggle **Fix Leg Collision**, then turn **Enabled** back on.

A few rules:

- A walker needs at least two legs, all about the same length. One with exactly two stands upright.
- Every leg has two joints, a hip and a knee.
- The legs can point in any direction when you attach them.
- A physics object can have one IK Controller, and a world can have 24 working walkers.

New joints are too weak to carry a walker, so the gates change their defaults: **Power** 5000 and **Active Damping** 100
on a servo, and **Smooth Time** 0.05 on a rigid joint. Joints with your own values stay as they are.

## License

MIT, like the rest of the repo.
