# Lua API

```lua
local Trains = require("@train_signals/server/api")
```

A side is `"Front"` or `"front"`, `"Back"` or `"back"`, `Trains.FRONT` (1), or
`Trains.BACK` (2); any other side raises an error, in `Trains.setStops` too. A mount is a
rail mount component.

## Junctions

| Function | What it does |
|---|---|
| `Trains.junction(mount, side)` | Returns `{ branch, branches, heldBy }`: the branch, how many rails leave that side, and the id of the train that has it reserved, or nil. |
| `Trains.setBranch(mount, side, index)` | Sets the branch, counted from 0 at the left. An index past the last branch takes the last one, and one below 0 takes the first; on a mount placed so recently that the mod hasn't added it yet, the branches are the rails linked to it. Returns false and the reason when `mount` isn't a rail mount, when a train has the junction reserved, or when the junction's signal has Branch Override set. |
| `Trains.setRouteHook(fn)` | `fn(trainId, mount, side, branches)` picks a junction's branch when a train reserves it: return an index, or nil to leave it to the train's way. Pass nil to remove it; anything else but a function raises an error. |

```lua
Trains.setRouteHook(function(trainId, mount, side, branches)
    if trainId == expressId then
        return 0
    end
    return branches - 1
end)
```

## Stations

| Function | What it does |
|---|---|
| `Trains.setStops(list)` | Adds Stations beside the Station gates: a list of `{ id, name, mount, side, limit, priority, enabled }`. `side` is the side a train leaves the mount through as it arrives (nil: either). `id` is a string that should stay the same across calls (default: the place in the list). `limit` nil or -1 means none, and 0 or `enabled = false` closes it. Two entries with the same `id` raise an error. Returns how many entries were left out for having no name or mount. Calling it again with the same Stations only changes their `limit`, `priority`, and `enabled`, so it is fine to call every tick; adding or removing a Station, or changing one's `name`, `mount`, or `side`, makes every train look for its way again. |
| `Trains.setStation(trainId, name)` | Sends the train to the Station named `name` (nil: none). A train with a Train Controller follows the controller instead. Returns false when there is no such train. |

## Events

| Function | What it does |
|---|---|
| `Trains.onArrived(fn)` | Calls `fn(event)` each time a train comes to a full stop at its Station. Returns a function that stops the calls. |
| `Trains.onDeparted(fn)` | Calls `fn(event)` each time a train leaves the Station it arrived at, including when it is lifted off the rails, deleted, or coupled to another train there. Returns a function that stops the calls. |

An event is `{ train, name, station, mount, time }`: the train's id (as in
`Trains.trains()`), its Train Controller's Name, the Station's name, the Station's rail
mount, and the `os.clock()` time it stopped or left. The calls come once a tick, right
after the Station gates pulse Arrived and Departed. A function that raises is written to
the server log, and the others are still called.

Call the returned function when your script no longer needs the events, as when it
reloads, or the calls go on:

```lua
local visits = {}
local stopped = Trains.onArrived(function(event)
    visits[event.station] = (visits[event.station] or 0) + 1
    print(`{event.name or event.train} is at {event.station}`)
end)

-- later
stopped()
```

## Blocks and trains

| Function | What it does |
|---|---|
| `Trains.blockOf(mount, side)` | The id of the block past that side, or nil. |
| `Trains.holderOf(blockId)` | The id of the train holding the block, or nil. |
| `Trains.trains()` | Every train as a table of the fields below. |
| `Trains.signals()` | Every signal as `{ component, mount, side, block, chain }`. |
| `Trains.mounts()` | Every mount as `{ id, component, block, colorBlock, color, shown }`; colors are `{ r, g, b }`. |
| `Trains.crossings()` | Every pair of rails that share a block with no mount between them, as `{ x, y, rails, block, gap, crossing }`; `gap` is in studs. |

A train from `Trains.trains()` has these fields; nil means the train has none:

| Field | |
|---|---|
| `id` | The train's id, as events and `Trains.holderOf` give it. A train keeps it when cars are added or removed; when two trains are coupled, one of the two ids stays. |
| `name` | Its Train Controller's Name. |
| `managed` | Whether the mod drives it: every rail follower is attached, and one is on known track. A lifted train holds nothing and has no route. |
| `speed` | Its speed, in studs per second. |
| `cap` | The speed the mod holds its followers to, in studs per second; nil while it runs at its own top speed with nothing ahead. |
| `limit` | What it stops for: `"block"`, `"red"`, `"end"`, `"train"`, `"against"` (a signal facing the other way), `"stop"`, or `"clear"`. |
| `signal` | The signal gate at that point. |
| `distance` | Studs from its front to that point. |
| `front` | Studs from its front rail follower to its front: its Train Controller's Front Offset, else how far the car there reaches ahead of the follower. |
| `braking` | How fast it slows down, in studs per second per second: its Train Controller's Braking, else the Train Settings rule's, a fifth on micro rails. |
| `followRate` | How quickly, per second, its followers take up a lower speed, as the mod measured it. |
| `blocked` | Whether it stands before a signal that faces the other way. |
| `error` | Why the mod stopped it. |
| `station` | The Station it is sent to. |
| `route` | `"found"`, `"pending"`, `"none"`, or `"full"`. |
| `routedTo` | The rail mount of the Station its route ends at. |
| `parked` | The name of the Station it stands at. |
| `passing` | The rail mount of a Station it was sent to too late to stop at, which it drives past and comes back round to. |
| `lastStation` | The name of the last Station it stopped at. |
| `stopDistance` | Studs left to its Station along its route; 0 while it stands there. |
| `held` | The ids of the blocks it holds. |
| `followers` | Its rail followers, each `{ kind, x, y, z, rail, block, grid, scale }`, with scale 0.2 on micro rails. |
| `grids` | The grids of its cars. |

## Upkeep

| Function | What it does |
|---|---|
| `Trains.setColoring(on)` | Turns coloring mounts by block on or off while the server runs, in place of the Train Settings rule's Color Rails by Block. `nil` goes back to the rule. When off, mounts keep their colors. |
| `Trains.rescan()` | Looks for new and changed trains now. |
| `Trains.rebuild()` | Works out the blocks again, for after changing many rails at once. |
| `Trains.network()`, `Trains.stats()`, `Trains.resetStats()` | The network's size and build time, and timing numbers. |
| `Trains.record(on)`, `Trains.events()` | Turns the event log on or off, and returns the events since the last call. |
