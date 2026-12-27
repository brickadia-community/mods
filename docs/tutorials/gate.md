# Make a gate

This tutorial builds **Array Average**, an exec gate. Each pulse to its Exec input averages the
numbers in an Array Var, outputs the average and how many numbers it found, and pulses Exec
Out.

The finished mod is
[`examples/example_gate`](https://github.com/brickadia-community/mods/tree/main/examples/example_gate).

A gate has two parts:

- the **define stage** declares the component (its ports) and the gate brick that carries it;
- the **server stage** runs when a pulse arrives and sets the outputs.

## 1. Create the mod

[Create a mod](../modding/create-a-mod.md) named `example_gate`, and set its `name` to
`Example Gate`. Steps 2 to 5 go in `define/define.luau`, so the gate's id is
`example_gate:array_average`.

## 2. Add an `NSLOCTEXT` helper

Names and descriptions players read go through `NSLOCTEXT(namespace, key, text)`. A small
helper keeps the namespace in one place:

```luau
--!strict

local function text(key: string, source: string)
    return NSLOCTEXT("example_gate", key, source)
end
```

## 3. Add the component

`Content.Component.Define` declares what the gate is. The text fields are what players see in
the catalog:

```luau
Content.Component.Define("example_gate:array_average", {
    displayName = text("array_average", "Array Average"),
    summary = text(
        "array_average_summary",
        "Outputs the average of the numbers in the Array Var wired to Array on each execution pulse. Skips entries that aren't numbers."
    ),
    category = text("category", "Math - Advanced"),
    searchTags = text("array_average_tags", "average mean array list numbers"),
    icon = "Component_Gate",
    fields = {
        -- the fields come next
    },
})
```

- `summary` is the gate's tooltip. The game's own gates start it with a verb and name ports
  in Title Case, without quotes.
- `category` files it with the game's gates of the same kind. A new name makes a new category.
- `searchTags` are extra words the catalog search matches, lowercase and space-separated.
- `icon = "Component_Gate"` is the icon mod gates use for the component.

## 4. Add the ports

Every port is a field, and fields appear on the gate in the order you list them. Field names
must be valid Luau identifiers; Lua reads and writes each field by its name, as in
`gate.Average`. `displayName` is the label on the port.

The inputs. `type = "exec"` makes a pulse, and `wire = "input"` makes a port. An Array Var
Ref wire connects to a `Component` field, and `tooltip` shows when a player hovers it:

```luau
        {
            name = "Exec",
            type = "exec",
            wire = "input",
            displayName = text("exec", "Exec"),
        },
        {
            name = "Array",
            type = "Component",
            wire = "input",
            displayName = text("array", "Array"),
            tooltip = text("array_tip", "An Array Var Ref holding the numbers to average."),
        },
```

The outputs. `saved = false` keeps them out of world saves, since the server sets them again on
the next pulse. The game's gates call their main exec output Exec Out, and gates in this repo
add a boolean Failed output:

```luau
        {
            name = "Average",
            type = "number",
            default = 0,
            wire = "output",
            saved = false,
            displayName = text("average", "Average"),
        },
        {
            name = "Count",
            type = "integer",
            default = 0,
            wire = "output",
            saved = false,
            displayName = text("count", "Count"),
        },
        {
            name = "ExecOut",
            type = "exec",
            wire = "output",
            displayName = text("exec_out", "Exec Out"),
        },
        {
            name = "Failed",
            type = "boolean",
            wire = "output",
            saved = false,
            displayName = text("failed", "Failed"),
            tooltip = text("failed_tip", "Whether the last pulse found no numbers to average."),
        },
```

## 5. Add the gate brick

A component needs a brick to sit on. `gate = true` builds a gate brick from the component's
wire ports, and `icon` is its picture in the catalog:

```luau
Content.BrickAsset.Define("example_gate:array_average_gate", {
    gate = true,
    components = { "example_gate:array_average" },
    icon = "base:brick_icons/chart-line",
})
```

The icons are the `base:brick_icons/...` textures. `Saved/Mods/.types/BrickadiaContentIndex.json`
lists all of them (see [The game's API docs](../modding/api-docs.md)).

## 6. Handle `Execute`

`server/server.luau` makes the gate work. It finds the component the define stage made, then
handles `Execute`, which runs whenever a pulse reaches Exec. `ev.component` is the gate, and
its fields read as plain values. The game also runs `Execute` with Exec low, as when a script
outside the handler writes one of the gate's outputs, so the handler returns unless Exec is
set; without that check, such a write would pulse Exec Out:

```luau
--!strict

local ArrayAverage = assert(Content.Component.Get("example_gate:array_average"))

ArrayAverage.Execute:Intercept(function(ev)
    local gate: any = ev.component
    -- The game also runs Execute with Exec low, as when a script outside this handler
    -- writes one of the outputs. Only a pulse to Exec should average.
    if not gate.Exec then
        return
    end
    -- Array is nil when nothing is wired to it.
    local array = gate.Array
    local values = if typeof(array) == "ArrayVar" then array.value else {}
```

`typeof` names the component wired to Array, so a Map Var or another gate wired there reads as
no values. An Array Var's `value` is a list of its elements.

An Array Var holds one type: the game converts every element to the type of the first, so an
array of text or vectors has no numbers at all. Integer elements are their own type in the
game's Luau, so `integer.tonumber` converts them. A number field takes only a finite number,
so the loop skips NaN and infinities, which an Array Var can hold:

```luau
    -- The numbers to average. An Array Var can hold NaN and infinities, which a number
    -- field refuses, so they are skipped too.
    local numbers = {}
    for _, value in values do
        if typeof(value) == "integer" then
            value = integer.tonumber(value)
        end
        if typeof(value) == "number" and value == value and math.abs(value) ~= math.huge then
            table.insert(numbers, value)
        end
    end
```

Then the average. Two numbers near the largest one can add up to an infinity though their
average fits, so then it divides each number first:

```luau
    local count = #numbers
    local sum = 0
    for _, n in numbers do
        sum += n
    end
    local average = if count > 0 then sum / count else 0
    -- Numbers near the largest one (about 1.8e308) can add up past it, so then divide
    -- each one first.
    if math.abs(average) == math.huge then
        average = 0
        for _, n in numbers do
            average += n / count
        end
    end
```

Setting an output field sends the value down its wires. Setting `gate.ExecOut = true` pulses
Exec Out after the other outputs are set, so gates wired to it read the new Average. It fires
every time, even when Failed is true. An integer field like Count takes a plain number:

```luau
    gate.Average = average
    gate.Count = count
    gate.Failed = count == 0
    gate.ExecOut = true
end)
```

## 7. Try it

1. Add `example_gate` to your world (see [Worlds and mods](../modding/worlds.md)), then load
   the world. To run the finished mod instead, copy `examples/example_gate` over yours (see
   [Install an example](README.md#install-an-example)).
2. Find **Array Average** in the gate catalog under Math - Advanced, or search for "mean".
3. Place an Array Var, add a few numbers to it, and wire its Array Var Ref output to Array.
4. Wire something that pulses (a button, a Clock) to Exec.

After editing `server/server.luau`, run `br.Content.Reload` to load the change. A change to
`define/define.luau` (a new field or port) needs the world loaded again
([Console commands](../modding/commands.md)).

## Try it from chat

With the Execute Lua permission ([Intro to Brickadia Luau](intro-luau.md)) you can drive the
gate from chat. Aim at the Array Var and keep its component in a global, then fill it:

```text
$ list = ctx.targetBrick.components[1]
$ list.value = { 2, 4, 9 }
```

Aim at the Array Average gate, keep it too, and pulse it by hand as a wire would:

```text
$ gate = ctx.targetBrick.components[1]
$ gate.Exec = true
```

Read the outputs. `gate.Average, gate.Count, gate.Failed` prints `5`, `3` and `false`:

```text
$ gate.Average, gate.Count, gate.Failed
```

## Expected results

With the Array Var wired to Array, each row sets its values and pulses Exec. Exec Out pulses
every time: wired to the game's Toggle gate, it flips the Toggle on each pulse.

| Array Var | Average | Count | Failed |
|---|---|---|---|
| `{ 2, 4, 9 }` | 5 | 3 | false |
| `{ 2, 4, 9, 1 }` | 4 | 4 | false |
| `{ 0.5 }` | 0.5 | 1 | false |
| `{ 1i, 2i }` (integers) | 1.5 | 2 | false |
| `{}` | 0 | 0 | true |
| `{ "a", "b" }` (text) | 0 | 0 | true |
| `{ 0 / 0, math.huge, 1, 3 }` | 2 | 2 | false |
| `{ 1e308, 1e308, -1e308 }` | 3.333e307 | 3 | false |
| nothing wired to Array | 0 | 0 | true |
