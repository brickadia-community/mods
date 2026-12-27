# The define and server stages

A mod's scripts run in two stages, at different times and in different Luau VMs. The define
stage says what exists: bricks, components (gates), weapons, game rules, and structs. The server
stage makes them work while the world runs.

## At a glance

| | Define stage | Server stage |
|---|---|---|
| Files | `define/define.luau`, `define/updates.luau`, `define/final.luau` | `server/server.luau` |
| Runs | once when a world starts or reloads, before the world exists | once when the world starts, after the define stage |
| Job | create and edit content definitions | hooks, game logic, component handlers, tasks |
| Globals | `Content`, `NSLOCTEXT`, `LOCTABLE`, `print`, `require` and the core libraries | the whole game API: `Game`, `Player`, `Brick`, `Entity`, `task`, hooks and the rest |
| VM | one VM shared by every mod's define scripts | a second VM shared by every mod's server scripts |

Every file is optional. A mod that only adds a game rule's logic to base content needs only
`server/server.luau`. A mod that only adds bricks needs only `define/define.luau`.

## The define stage

Define scripts build plain Luau tables under `Content`. When the stage ends, the game checks
every table, compiles it into game types, and sends the definitions to clients as they join.

The stage has three phases. Within a phase, mods run in dependency order, and every mod finishes
a phase before any mod starts the next one:

| File | Runs | Use it to |
|---|---|---|
| `define/define.luau` | first | declare new content with `Define`, `Copy` and `Derive` |
| `define/updates.luau` | second | edit, derive from or remove other mods' definitions |
| `define/final.luau` | third | make last changes after every mod's updates |

```luau
--!strict
-- define/define.luau: a new component, made from nothing
Content.Component.Define("my_mod:counter", {
    displayName = NSLOCTEXT("my_mod", "counter", "Counter"),
    fields = {
        { name = "Exec", type = "exec", wire = "input" },
        { name = "Count", type = "integer", default = 0, wire = "output" },
        { name = "ExecOut", type = "exec", wire = "output" },
    },
})
```

```luau
--!strict
-- define/updates.luau: change content another mod defined
local pistol = Content.Weapon.Get("base:weapons/pistol")
if pistol then
    pistol.displayName = NSLOCTEXT("my_mod", "pistol", "Old Faithful")
end
```

A content id is `package:path`, and a mod can only define ids under its own `modId`. Any mod can
`Get`, `Copy` or `Derive` from another mod's ids.

The define stage has no game to look at: no players, no bricks, no `task`. Calling `Player` or
`Game` there fails because those globals don't exist. `math.random` is seeded from each file's
mod id and path, so it gives the same numbers every time.

## The server stage

`server/server.luau` runs once when the world starts, in dependency order. It runs only on the
server; clients never run mod Luau.

Top-level code runs before the world's save has loaded, so no saved bricks or entities exist yet
and no player has joined. Connect hooks at the top level, and wait for `Game.Loaded` before you
look at the world or change it. That includes adding a component, and placing a logic gate or any
other brick with a component on it:

```luau
--!strict
Game.Loaded:Observe(function()
    print("World loaded with", Game.entityCount, "entities")
end)
```

Hook handlers can't yield. To wait, start a task with `task.spawn`, `task.delay` or
`task.every`. Tasks belong to the mod that started them, and a hot reload cancels them.

## How the two stages connect

Nothing you create in the define stage's VM reaches the server stage: not a global, not a table,
not a module's state. The two connect through content ids. The define stage creates a
definition under an id, and the server stage looks it up by that id and attaches behavior:

```luau
--!strict
-- server/server.luau: make the counter from define.luau count
local Counter = assert(Content.Component.Get("my_mod:counter"))
local counts: { [any]: integer } = setmetatable({}, { __mode = "k" }) :: any

Counter.Execute:Intercept(function(ev)
    local gate = ev.component
    if not gate.Exec then
        return
    end
    counts[gate] = (counts[gate] or 0i) + 1i
    gate.Count = counts[gate]
    gate.ExecOut = true
end)
```

A module can be shared between the stages' files: `server/server.luau` can
`require("../define/gate_specs")`. Each stage still loads its own copy, so a value changed in one
stage's copy doesn't show in the other. Keep such modules to constant data, such as a table of
gate specs that both stages read.

An `integer` field needs whole numbers written with an `i`, such as `0i` and `1i`. A plain `1` is a
`number`, and your editor underlines it. To get suggestions for the fields of `ev.component`, see
[Autocomplete component fields](luau-setup.md#autocomplete-component-fields).

For a full working gate, see the [custom gate tutorial](../tutorials/gate.md).

## Reload

`br.Content.Reload` reloads definitions and scripts that changed, without restarting the world.
It disconnects the reloaded mod's old hooks, cancels its tasks and runs its `server.luau` again.
The mods that depend on a reloaded mod reload with it. Adding or removing a mod needs a world
reload. See [Console commands](commands.md).

## Common mistakes

- Calling the game API (`Player`, `Game`, `Brick`, `task`) in a define script: those globals
  don't exist there.
- Setting a global in `define.luau` and expecting `server.luau` to see it: they run in different
  VMs.
- Reading saved bricks at the top of `server.luau`: the save hasn't loaded yet. Use `Game.Loaded`.
- Placing logic gates or adding components at the top of `server.luau`: it works on a hot reload, when
  the world is already there, but not when a world loads. Use `Game.Loaded`.
- Calling `task.wait` inside a hook handler: handlers can't yield. Start a task instead.
- Editing another mod's content in `define.luau`: the other mod may not have defined it yet if
  it doesn't load first. Use `updates.luau`, which runs after every mod's `define.luau`.
