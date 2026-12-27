# Train Signals

Share code: `213-t41-h6a`.
View [In-Game](steam://run/2199420//?galleryMod=213-t41-h6a) or in the [Gallery](https://brickadia.com/gallery/213-t41-h6a).

Train Signals (`train_signals`) keeps trains on the game's rails from running into each
other, with signals and stations in the style of Factorio. It needs
[lib_helpers](../../lib_helpers/docs/README.md), which the game loads with it.

- **Rail Signal** and **Chain Signal** gates split your rails into
  [blocks](https://wiki.factorio.com/Rail_signal). Only one train at a time may be in a
  block, and a train stops at a red signal until the block ahead is free.
- **Station** gates mark where trains stop, and a **Train Controller** sends its train
  from Station to Station by the shortest free way.
- The **Rail Block Color Tool** colors your rails by block, so you can see them, and the
  **Rail Signal Tool** puts signals at rail mounts for you.

The [Lua API](api.md) page lists the functions for scripts.

## In-game guide

Type `/trains` in chat for a short guide, and `/trains <topic>` for one page: `signals`,
`chain`, `junctions`, `stations`, `controller`, `routing`, `place` (the Rail Signal Tool), or
`tool` (the Rail Block Color Tool).

## Quick start

Make a block:

1. Place a **Rail Signal** gate next to a rail mount.
2. Wire its **Mount Branch** output into the mount's **Forward Branch** input. The track
   past the mount's Front is now its own block. For the track past its Back, wire
   **Backward Branch** instead.
3. Wire **Color** into a light, so it shows green, yellow, or red.

Run a train:

1. Place a **Station** gate by the rail mount where trains should stop. Wire the mount's
   **Train Nearby** output into its **Mount Nearby Train** input, and set its **Station
   Name**, for example `A`.
2. Place a **Train Controller** on any car of the train and set its **Station** to `A`.

## Where to put signals

![A Chain Signal before a junction, a Rail Signal on each track after it, and each block in its own color](images/junction-signals.svg)

The rails between signals form one block. These rules of thumb follow
[Factorio's signal tutorial](https://wiki.factorio.com/Tutorial:Train_signals):

- **Chain Signal In, Rail Signal Out.** Put a Chain Signal where trains enter a junction
  or a flat crossing, and a Rail Signal on each track that leaves it. A train then waits
  at the Chain Signal until it can drive all the way through, so it never stops inside
  the junction.
- **Leave room for a whole train.** Space Rail Signals at least a train's length apart,
  so a stopped train fits in its block.
- **Signals make track one-way.** A signal wired to Forward Branch lets trains past only
  in the mount's Forward Direction, out through its Front; one wired to Backward Branch,
  only the other way. A mount with no signal lets trains through both ways.
- **Two-way track needs a signal for each direction**, at the same mounts: one wired to
  Forward Branch and one to Backward Branch. On two-way single track, make every signal
  onto and along it a Chain Signal (a reversing loop at its end counts as part of it),
  and put the first Rail Signal past it, where a train can wait. Otherwise two trains can
  drive in from both ends and meet head on.
- **Give a Station its own block.** Put a Rail Signal on the Station's rail mount, wired
  to Forward Branch, and another before the Station.
- **Let a branch move away first.** Put a branch's first signal where it is at least 6
  studs from the other track (a fifth of that on micro rails). Closer tracks share a
  block, since trains on them would touch.
- **Switch junctions through the signal.** A signal on a junction's side takes over the
  mount's branch input, so wire your switch into the signal's **Branch Override**
  input instead.
  While a train has a junction reserved, its branch can't change.

### Two trains in one junction

Only one train at a time can be in a block. If a whole junction is one block, a train in it
holds up every other train, even one whose way doesn't touch its own. Signals inside the
junction split it into smaller blocks.

![Two tracks joined by a crossover, with a Chain Signal halfway along it that splits the junction into a block for each track](images/split-junction.svg)

For two tracks that run the same way, with a crossover between them:

1. On each track, put a Chain Signal before the junction and a Rail Signal after it.
2. Put a rail mount halfway along the crossover, and a Chain Signal on it for the way
   trains cross.
3. Keep the two tracks at least 13 studs apart. The middle of the crossover is then more
   than 6 studs from both, so it shares a block with neither.

Trains that stay on their own tracks now go through at the same time. A train that crosses
over needs both blocks, and waits until both are free. To check your build, color the rails
with the [Rail Block Color Tool](#rail-block-color-tool): the two tracks get different
colors.

Tracks that cross each other flat always share a block, so signals can't split those.

## Gates

Each gate has ports on its body only for the ones most builds wire. The ports marked
"menu" in the tables below aren't on the body: to wire one, wire to the gate itself and
pick the port from the gate's wire menu.

### Rail Signal and Chain Signal

| Port | Type | What it does |
|---|---|---|
| Mount Branch (out) | integer | Wire into a rail mount's Forward Branch or Backward Branch. It passes the branch on, so the junction stays as it was. |
| Color (out) | color | The signal's light. |
| Force Red (menu) | boolean | Keeps the signal red. A train that already has the block still goes. |
| Branch Override (menu) | integer | Overrides the branch of the rail: 0 is the leftmost branch, 1 the next, and so on. While it is 0 or more, it blocks the junction's own branch: the rail's branch inputs and a Train Controller's Branch Up and Branch Down no longer switch it. A train with a Station still takes its route's branch, and keeps it until it has passed. -1 (the default) turns the override off. |
| Occupied (out, menu) | boolean | Whether a train is in the block. |
| Reserved (out, menu) | boolean | Whether a train has reserved the block but isn't in it yet. |
| Error (out, menu) | text | Why the signal doesn't work, or empty. |
| Green, Yellow, Red (out, menu) | boolean | One light per color. Exactly one is on, matching Color. |
| Blue (out, menu) | boolean | Chain Signal only: on while it is blue. |
| Icon (out, menu) | text | The signal's state as a colored icon, for text on a sign or a display. |

For a signal with three lamps, wire Green, Yellow, and Red from the signal's wire menu to
one lamp each.

A Rail Signal is green when its block is free, yellow when a train has reserved it, and
red when a train is in it, Force Red is on, or it has an error.

A [Chain Signal](https://wiki.factorio.com/Rail_chain_signal) lets a train past only
when the track is clear all the way to the block past the next Rail Signal, or to the
train's Station. It shows green when every way out ahead is free, blue when only some
are (whether a train goes depends on where it's going), and red when none is. A way that
runs into the back of a signal is no way out, so when each one does, the light is red.

Other mods can [add signals](api.md#add-your-own-signals) that work with these.
[Train Pre-Signals](../../train_pre_signals/docs/README.md) adds the entry, exit, and combo
signals of OpenTTD.

### Station

Several Stations can share a **Station Name**. A train sent to that name goes to the
[best free one](https://wiki.factorio.com/Train_stop): the highest Priority, then the
nearest, where each other train already heading for a Station counts against it. It
stops with its front at the rail mount, and only when heading in the mount's Forward
Direction; trains going the other way pass by. It arrives once it has come to a
full stop there. A train sent to a Station too close to stop at by its Braking drives on
past it and comes back round to it. A train sent somewhere else in the last 30 studs before
its Station stops there first, backing up if it went past, and then heads for the new
Station without arriving.

| Port | Type | What it does |
|---|---|---|
| Enabled (menu) | boolean, on | Off, trains pass by. A train already here stays until it is sent on. |
| Mount Nearby Train | boolean | Wire the rail mount's Train Nearby output in here. It only tells the Station which mount it is at. |
| Station Name | text | The name Train Controllers use to send trains here. |
| Limit (menu) | integer, -1 | How many trains may come here at once, counting the one here. 0 closes it; -1 means no limit. |
| Priority (menu) | integer, 50 | From 0 to 255; higher is picked first. |
| Arrived (out) | exec | Pulses once a train has come to a full stop here. |
| Departed (out) | exec | Pulses when the train that arrived here departs. |
| Present (out) | boolean | Whether a train is standing here. |
| Full (out) | boolean | Whether as many trains are coming as Limit allows. |
| Coming (out, menu) | boolean | Whether a train is on its way here. |
| Occupied (out, menu) | boolean | Whether a train is in the block just before this Station. |
| Heading (out, menu) | integer | How many trains are coming here, counting the one here. |
| Error (out, menu) | text | Why trains can't stop here, or empty. |

When every Station with a name is full or closed, a train sent there waits at its
Station or at the next signal, with Blocked on, until one has room. A waiting train also
holds up the trains behind it, so give busy Stations a high enough Limit.

### Train Controller

A train needs one Train Controller, on any car. Cars joined by joints are one train, and
the front is whichever end the train is heading toward.

| Port | Type | What it does |
|---|---|---|
| Station | text | Where the train goes. Change it to send a train on; one about to stop at a Station stops there first. Empty, it goes nowhere by itself. |
| Name (menu) | text | A name for the train, shown at the start of Error and in the server log. |
| Top Speed (menu) | number | In studs per second, up to 200; 0 keeps the followers' own speed. |
| Acceleration (menu) | number | In studs per second per second, up to 50; 0 uses the Train Settings rule's Acceleration. |
| Braking (menu) | number | In studs per second per second, up to 50; 0 uses the Train Settings rule's Braking. |
| Front Offset (menu) | number | Studs from the front rail follower to the train's front, up to 200. The train stops with its front there at Stations and before red signals. -1 (the default) measures it from the bricks of the car at whichever end leads. |
| Branch Up, Branch Down (menu) | exec | For a train you drive yourself (Station empty): switches the next junction ahead to the next branch up or down. |
| Previous Car (menu) | integer | For cars no joint connects (see below). |
| Arrived (out) | exec | Pulses once the train has come to a full stop at its Station. |
| Departed (out) | exec | Pulses when the train departs from the Station it arrived at. |
| Blocked (out, menu) | boolean | Whether the train waits at a signal, behind a train, or for room at its Station. |
| Waiting For (out, menu) | text | What it waits for while Blocked is on: the Name of the train in its way, "a signal with Force Red on", "a signal that faces the other way", "room at *Station*", or "a way to *Station*". A train with no Name shows as "train" and its number. A signal from another mod can show a text of its own. Empty when Error says why the train is stopped. |
| Last Station (out) | text | The last Station it stopped at. |
| Seconds at Station (out) | number | Counts up while it stands at its Station. |
| Speed (out, menu) | number | Its speed, in studs per second. |
| Speed Limit (out, menu) | number | The fastest it may go right now: its Top Speed, lowered so it can stop in time for what is ahead. |
| Distance to Station (out, menu) | number | Studs left to its Station; -1 with no way there. |
| Next Car (out, menu) | integer | For cars no joint connects (see below). |
| Failed (out, menu) | boolean | Whether Error has a message. |
| Error (out) | text | Why the controller can't drive the train, or why the last Branch Up or Down didn't work. |

On micro rails, a controller's own Top Speed, Acceleration, and Braking are a fifth of
what it is set to, as the Train Settings rule's rates are.

**Cars no joint connects**: put a controller on each and chain them front to back, each
one's Next Car into the Previous Car of the one behind. The controller with nothing in
Previous Car drives the train; the others only show its state.

### Loops

A loop of track with a few Rail Signals runs trains you drive yourself. Face every rail
mount the way the trains go round, and wire each signal's Mount Branch into its mount's
Forward Branch. Give each train Motor followers set to a speed, from a Variable as
[Trains and routing](#trains-and-routing) shows, and a Train Controller with an empty
Station. The trains run on round the loop, and a train that comes to a red signal stops
until the block past it is free. Make at least one more block than there are trains, or
every train ends up waiting for the next.

### Schedules

To visit `A`, `B`, and `C` in turn and stop 4 seconds at each:

1. Fill an **Array Variable** with `A`, `B`, `C`.
2. Wire the controller's **Seconds at Station** into a **Greater/Equal** gate's Input A,
   with Input B at 4.
3. Wire its Output into an **Edge Detector (Exec)**, and On Rising Edge into a
   **Counter**'s Exec. Set its Count to 3, the number of Stations.
4. Wire the Counter's Output into a **Get Array Element**'s Index, the Array Variable
   into its Array Var Ref, and a **Clock**'s Pulse into its Exec.
5. Wire Get Array Element's Value through a **Buffer (Ticks)** into the controller's
   Station. The game needs a buffer on a loop of wires.

### Parking lots

Give each lane's Station the same Station Name. Put a Chain Signal before the lot, a Rail
Signal at the start of each lane, and a Chain Signal at the end of each lane. Trains spread
over the lanes: a train takes a lane no other train is heading for, and one waiting at the
Chain Signal before the lot takes any lane that is free. With no lane free, it waits until
one is. Set each lane's Limit to 1 to keep a lane for one train at a time; then a train
with every lane taken waits at the signal before the lot with Blocked on.

### Stations at the end of a line

A train can leave a dead end the way it came, driving backward. It needs Motor followers
that run at their own Speed, without an engine.

![A two-way track that splits into two platforms, each with a Station at its end and a Rail Signal in and a Chain Signal out at its entrance](images/dead-end-stations.svg)

The track:

1. Turn the last rail mount of each platform so its Front faces the end of the track, and
   wire its Train Nearby into the Station's Mount Nearby Train. That mount needs no signal.
2. On the mount at the platform's entrance, put a Rail Signal for trains coming in and a
   Chain Signal for trains going out. Make the platform longer than your longest train.
3. Give the platforms at one end the same Station Name, and set each Station's Limit to 1.
   Run at least one train fewer than there are platforms in all, or every train ends up
   waiting for another to leave.
4. The track between the platforms is two-way, so any other signals along it are
   [Chain Signals, one for each direction](#where-to-put-signals).

The train, going back and forth between `East` and `West`, with every Motor follower facing
`East`:

1. Build the [schedule](#schedules) with those two Stations, and set the Counter's Count
   to 2.
2. Wire Get Array Element's Value into Input A of an **Equal** gate too, and set its Input B
   to `West`.
3. Wire Equal's Output into a **Select** gate's Select B. Set Input A to the train's speed,
   such as 70, and Input B to the same speed below 0, such as -70.
4. Wire Select's Output into the Speed of every Motor on the train.

At each stop, the train turns around, looks for its way to the next Station, and leaves once
the track out is free.

### Level crossings

To drop a road gate while a train crosses the road:

1. Put a Rail Signal just before the crossing and another just past it, so the crossing
   is a block of its own.
2. Wire the first signal's **Occupied** and **Reserved**, from its wire menu, into an **OR**
   gate.
3. Wire the OR gate's Output into a **Select** gate's Select B, with Input A at 0 and
   Input B at 90.
4. Wire Select's Output into the Target Angle of a **Bearing (Servo)** that holds the
   boom, standing up at 0. Raise its Power if it can't hold the boom up.

The boom drops as soon as a train reserves the crossing, before the train gets there, and
lifts once the train has left it.

### Errors

Signals:

- "Wire Mount Branch into a rail mount's Forward Branch or Backward Branch input."
- "Mount Branch is wired into more than one Forward Branch or Backward Branch input. Wire
  it into only one."
- "Place the rail mount upright. To tilt or turn the rail, set the mount's Rail Angle."
- "No rail is linked to this side of the rail mount."
- "Another signal is already wired to this side of the rail mount."

Stations and Train Controllers:

- "Wire a rail mount's Train Nearby output into Mount Nearby Train."
- "Give the Station a Station Name."
- "Place the rail mount upright. To tilt or turn the rail, set the mount's Rail Angle."
- "No rail is linked to this rail mount's Back, so no train can arrive here."
- "This car has no rail follower, and no joint connects it to a car that has one."
- "This train has another Train Controller. Remove one of them, or wire the Next Car of
  the one in front into the Previous Car of the one behind."
- "No track leads to a Station named *name*."
- "Every Station named *name* is full or closed. The train waits until one has room."
- "A rail follower on this train has Branch Override set, so the train is stopped. Set
  Branch Override back to -1."
- "A rail follower on this train is detached, so the train is stopped."
- "A rail follower on this train isn't on a rail, so the train is stopped."
- "This train moved onto track another train has reserved, so it is stopped until that
  train leaves it."
- "The train isn't on a rail."
- "The next junction is reserved by *train*."
- "The next junction's signal has Branch Override set."
- "The train is too close to the next junction to switch it."
- "Too late to switch: the train can't stop before that branch, and the track past it
  isn't free."
- "The train is on its way to a Station. Empty its Station to switch junctions yourself."
- "No junction is ahead of the train."

## Blocks and colors

Tracks that cross with no mount between them, or come closer than 6 studs, share a block,
as in [Factorio](https://forums.factorio.com/116415) and
[Satisfactory](https://satisfactory.wiki.gg/wiki/Block_Signal). Tracks more than 20
studs apart in height pass over each other.

A rail shows the color of the mount you drew its link from, so draw each link out of the
mount whose block it is in. Mounts are colored only when you use the Rail Block Color
Tool, or while the Train Settings rule's Color Rails by Block is on (see
[Change the train settings](#change-the-train-settings)).

## Rail Block Color Tool

Take it from the item catalog (category `Tools`), or from an item spawner set to its
pickup. Shoot a rail mount with it: every mount joined to it by rails takes its block's
color, and Ctrl+Z undoes the whole shot. Its shots do no damage. You can only color bricks
you may build on, and
the track needs at least one signal. The tool only writes in chat when it couldn't color
something.

## Rail Signal Tool

Take it from the item catalog (category `Tools`), or from an item spawner set to its
pickup. Face the way trains should go and shoot a rail mount, or close to one: a Rail
Signal goes up beside it, wired into the side trains leave by (Forward Branch for its
Front, Backward Branch for its Back). Right click instead for a Chain Signal.

- Shoot the same kind again at that mount and side to remove the signal.
- Shoot with the other button to switch a Rail Signal to a Chain Signal, or back.
- A side that already has a signal you wired yourself, or one from another mod, stays as it is.

Each shot is one Ctrl+Z, and its shots do no damage. You can only place signals where you
may build, and they only fit full-size rail mounts.

## Trains and routing

Give each grid of a train one rail follower, and join cars with a ball joint halfway
between their followers. Rail Follower, Motor, Rigid, and Servo followers all work. If a
stopped train creeps along, a joint is under strain: rebuild it with the cars level and the
right distance apart.

A train sent to a Station takes the
[shortest free way](https://wiki.factorio.com/Railway/Train_path_finding) there. Busy
blocks, other trains, Force Red signals, and other Stations on the way count against a
way, and so does each other train heading for the same Station. It looks for a better way
every 10 seconds. A train that stops at a Chain Signal looks at once, and every 2 seconds
while it waits: if its way through the chain is taken, it takes the best way that is
free, even a longer one.

The mod stops a train with a follower whose **Branch Override** is 0 or more, since that
follower ignores the junctions, and a train with a follower that is detached or off its
rail. The Train Controller's Error says which.

A train lifted off the rails, with a follower detached or none on a rail, lets go of the
track it held and no longer counts toward its Station's Limit, so other trains can use
both. If it stood at a Station, it leaves it: Present turns off and Departed pulses. Put
back on the rails, it takes the block it stands in, or waits if another train holds it,
and looks for the way to its Station from where it is. Last Station keeps its value until
the train stops at a Station again.

A train that turns around lets go of the track it reserved ahead, reserves track the way
it now goes, and looks for the way to its Station from there. A train standing still turns
around as soon as its followers' Speed is set to drive it the other way, and a moving one
once it has gone half a stud back. When something pushes it back, it turns around after 3
studs, so a train rocking as it stops keeps its track. Both distances are a fifth of that
on micro rails. Once it has turned around, it stops before a signal it would pass the
wrong way, before the end of the track, and before track another train holds. A train
pushed onto track another train holds is stopped there, and its Train Controller's Error
says so, until the other train leaves that track.

Where two tracks join, the junction switches to the track the train comes by, so the train
goes back the same way if you reverse it. Once the train has left, the junction switches back.

The mod slows a train by lowering its followers' Speed (Top Speed on Servo followers).
The Train Controller keeps their own speed, so a world saved while a train is slowed gives
the train its speed back when it loads. A train with no Train Controller keeps the lower
Speed: to keep its speed, put a **Variable** holding the speed on the train and wire it
into each follower's Speed. Changing the Variable changes the train's speed.

## Change the train settings

Hosts change these for the whole server with the **Train Settings** game rule. In Edit
Game, add it to the game mode and set its fields. Without the rule, the defaults apply. A
change takes effect within half a second, on trains already running too.

| Field | Default | What it does |
|---|---|---|
| Color Rails by Block | off | Colors every rail mount, and so the rails leaving its front, by its block. When off, mounts keep their colors. |
| Acceleration | 4 | How fast trains speed up, in studs per second per second, from 0.5 to 50. A Train Controller's own Acceleration comes first. |
| Braking | 5 | How fast trains slow down, in studs per second per second, from 0.5 to 50. Trains plan their stops at Stations and red signals from it. A Train Controller's own Braking comes first. |

On micro rails, the rates are a fifth of these.

## Fixed values

These are the same on every server.

| Value | |
|---|---|
| Stopping before a red signal | 6 studs short of it |
| Stopping first at a Station before going on | when sent somewhere else in the last 30 studs before it |
| Tracks sharing a block | closer than 6 studs, or within 20 studs in height where they cross |
| Looking for a better way | every 10 seconds; every 2 at a Chain Signal; only a way that costs 10% less, unless the train's way through the Chain Signal it waits at is taken |
| Each other train heading for the same Station | counts as 600 more studs of track |
| Rail Signal Tool shot close to a rail mount | within 3 studs of it |

On micro rails, these distances are a fifth as long.

## Based on

Factorio's [rail signal](https://wiki.factorio.com/Rail_signal),
[chain signal](https://wiki.factorio.com/Rail_chain_signal),
[path finding](https://wiki.factorio.com/Railway/Train_path_finding), and
[train stop](https://wiki.factorio.com/Train_stop) rules, with Satisfactory's for tracks
that touch. Unlike Factorio, a Station takes trains in one direction only, and Branch Up
and Branch Down let you switch junctions for a train you drive yourself.

## Performance

The mod shares lib_helpers' time budget with other mods and spreads its work over ticks.
Changing the rails or signals makes it work out the blocks again; until it's done, trains
on that track take no new reservations.
