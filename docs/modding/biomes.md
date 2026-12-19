# Add a terrain biome

A world with terrain makes its ground from **terrain scripts**, Luau files the world keeps
with it. A **biome** is one kind of ground: a script under `Biomes/` that says how high the
ground is, what shape it has, and which bricks cover it. `World.luau` lists the biomes the
world uses and lays them out across the map.

Mods can't ship terrain scripts yet (see [Biomes in mods](#biomes-in-mods)), so a new biome
goes into a world's own scripts. A world whose scripts were never edited uses the game's
default scripts, which include a `Flat` biome that starts switched off.

The terrain API is typed in `BrickadiaTerrain.d.luau`, and the game's HTML reference has a tab
for it (see [The game's API docs](api-docs.md)). This page covers what those don't say.

For more examples, [Devlog #9 - Large Scale Terrain Generation](https://brickadia.com/blog/devlog-9-large-scale-terrain-generation/)
on the Brickadia blog shows a `Dunes` biome script, custom biomes made by testers, and
custom biomes blending into the default desert.

## Script files

```
World.luau            Terrain.registerWorld: the biomes, their layout, shared covers
Biomes/<Name>.luau    Terrain.registerBiome: one biome per file
```

`World.luau` calls `Terrain.registerWorld` with:

- `biomes`: the names of the active biomes, in order. `Terrain.biome.<Name>` is a biome's
  zero-based index in this list. It can also be a function that receives every biome found
  under `Biomes/` (`name`, `label`, `defaultEnabled` and more) and returns the names to use.
- `layout`: a function of the point `p` that returns the biome candidates there, each
  `{ biome = ..., weight = ..., region = ... }`. `Terrain.regions` spreads several biomes over
  the map as blended regions.
- `regionSize`: the approximate diameter of a biome region, in centimeters. Give it even with
  one biome (see [Things to know](#things-to-know)).
- `covers`: the covers every biome can use, each a list of 1 to 8 colors written
  `Color { 0xRRGGBB }`. Listing a color more than once makes it more common.

Each `Biomes/<Name>.luau` calls `Terrain.registerBiome` with:

- `name`: the file's name, without `Biomes/` or `.luau`.
- `label` and `color`: its name and map color in the Terrain Settings menu.
- `defaultEnabled`: `false` starts it switched off in a new world (the default is `true`).
- `unresolved`: `{ amplitude, wavelength }` pairs the game uses for conservative level-of-detail
  bounds. Required; a flat biome passes `{}`.
- `biome`: a function of the point `p` (a `TerrainVec3` in centimeters) that returns the
  ground: `height` above sea level, `distance` (the signed distance to the surface, negative
  inside the ground), and the bricks: `cover`, `tone`, `shape` and `surface`.
- `covers`, `foliage` and `prefabs` (optional): covers of its own, and the foliage it grows.

`Terrain.cover.<Name>` is the id of a cover from `World.luau`'s or the biome's `covers`.

## Write traced code

The game doesn't run a biome's `biome(p)` once per point. It calls it once, with `p` standing
for every point, and records what the function does with it into a program it then runs on
the whole terrain. `p.x`, `p.z` and anything computed from them are traced values
(`TerrainFloat`), not numbers.

- An `if` on a traced value doesn't work: there is no number to compare yet. Pick values with
  `Terrain.select(cond, a, b)`, chain them with
  `Terrain.when(cond, a):when(cond2, b):otherwise(c)`, and pick bricks with
  `Terrain.choose(cond, a, b)`.
- Conditions are numbers: `Terrain.lt`, `gt`, `le`, `ge` and `eq` give `1` or `0`.
  Multiply two for "and", and use `1 - x` for "not".
- Math on traced values goes through `Terrain`'s own functions: `Terrain.abs`, `min`, `max`,
  `clamp`, `lerp`, `smoothstep`, `floor`, `sqrt` and the others in the types.
- Plain Luau still works on constants, such as building a table of layers in a loop, as long
  as it doesn't depend on `p`.
- There is no `math.random` or `math.randomseed`. For variety, use the noise fields
  (`Terrain.noise`, `fbm`, `cell` and more), `Terrain.hash`, and `Terrain.seed`, the world's
  seed.

## Require other scripts

`require` takes a script's path from the root of the scripts folder, without `.luau`:
`require("World")`, `require("Biomes/Meadow")`. Relative paths don't work.

## Write a biome

This set of two scripts makes a world of flat meadow: grass on top, dirt below it, then stone.
It's the game's own `Flat` biome under a new name, switched on, with its height raised above
sea level.

### Write World.luau

```lua
--!strict

Terrain.registerWorld({
    biomes = { "Meadow" },
    regionSize = 100000,
    covers = {
        Grass = { Color { 0x3A7F3A } },
        Dirt = { Color { 0x6B4A2F } },
        Stone = { Color { 0x7A7A7A } },
    },
    layout = function(p: TerrainVec3)
        return { { biome = Terrain.biome.Meadow, weight = 1, region = p.xy } }
    end,
})
```

### Write Biomes/Meadow.luau

```lua
--!strict

local cover = Terrain.cover

local HEIGHT = Terrain.setting("meadow_height", {
    default = 1000,
    min = 100,
    max = 20000,
    step = 100,
    unit = "centimeters",
    label = "Ground height",
    tooltip = "How far above sea level the meadow is.",
})

Terrain.registerBiome({
    name = "Meadow",
    label = "Meadow",
    color = Color { 0x3A7F3A },
    unresolved = {},
    biome = function(p: TerrainVec3): TerrainBiomeOutput
        local depth = Terrain.surface(HEIGHT) - p.z
        local top = (1 - Terrain.bare()) * Terrain.lt(depth, 56)
        local brick = Terrain.when(top, Terrain.coverOnly(cover.Grass))
            :when(Terrain.lt(depth, 200), Terrain.coverOnly(cover.Dirt))
            :otherwise(Terrain.coverOnly(cover.Stone))

        return {
            height = HEIGHT,
            distance = Terrain.crags(p, HEIGHT, 0),
            cover = brick.cover,
            tone = brick.tone,
            shape = brick.shape,
            surface = brick.surface,
        }
    end,
})
```

- `Terrain.surface(HEIGHT)` turns the height into a world Z, so `depth` is how far a point is
  below the top of the ground.
- `Terrain.bare()` is `1` on steep bare rock, so grass covers the top 56 centimeters everywhere
  else. Dirt goes down to 200, and stone below that.
- `Terrain.crags(p, HEIGHT, 0)` is the distance to ground at that height, with no crags.
- `Terrain.coverOnly` makes plain bricks of one cover. `Terrain.bricks` sets their roughness,
  grain, blockiness, step and flags too, and `Terrain.tuft` and `Terrain.sunk` make tufts and
  sunken patches.

### Add the biome to a world

To keep a world's other biomes, put `Biomes/Meadow.luau` next to them and add `"Meadow"` to
the `biomes` list in its `World.luau`. Then check its `layout` function: that decides where
each biome appears, by its index in `Terrain.biome`. If `World.luau` already has covers named
`Grass`, `Dirt` and `Stone`, the biome uses them and needs no covers of its own.

## Add a setting

`Terrain.setting(key, options)` adds a setting to the Terrain Settings menu and returns the
value set there, or `default`. A changed setting applies when the terrain is generated again
(see [Edit a world's scripts](#edit-a-worlds-scripts)). The built-in `Flat` biome's height is
one:

```lua
local HEIGHT = Terrain.setting("Height", {
    default = 0,
    min = -2000,
    max = 4000,
    step = 10,
    unit = "centimeters",
    label = "Height",
})
```

- The value is a number or a boolean, the same type as `default`.
- `min`, `max` and `step` bound a number, and `whole = true` keeps it to integers.
- `unit` is `"centimeters"`, `"degrees"`, `"percent"` (stored as `0` to `1`) or
  `"multiplier"`.
- `label` and `tooltip` are what players read.
- `group` puts a world-level setting under a heading, and `biome` puts a setting from
  `World.luau` in a biome's section. A setting declared in a biome script is already in that
  biome's section: don't set `biome` there.
- `enables = true` makes a boolean setting the biome's on/off switch.

## Edit a world's scripts

1. Load the world as its host and run `br.Terrain.EditScripts`. It copies the world's terrain
   scripts to a temporary folder and opens them in your code editor.
2. Edit the files, or add new ones under `Biomes/`.
3. Run `br.Terrain.ApplyPending`, or press **Regenerate** in the Terrain Settings menu. The
   terrain is generated again from the edited scripts and any pending settings.
4. Save the world. The scripts are saved in it.

## Scripts in the world file

A world keeps edited scripts at `World/0/Terrain/Scripts/<name>.luau`, with an index of them
in `World/0/Terrain/Scripts/Index.json`:

```json
{ "Modules": ["Biomes/Meadow", "World"] }
```

- `Modules` lists every script by its `require` name: its path under `Scripts/`, without
  `.luau`. The key's case doesn't matter.
- Anything else is rejected as `script index is invalid or exceeds limits`: a bare list, a
  `scripts` key, file names with `.luau`, or objects in the list.
- There is a limit on the number of scripts and on their total size.
- A world whose scripts were never edited has no `Scripts` folder and uses the defaults.

Dig and fill edits to the ground are kept elsewhere in `World/0/Terrain/`, apart from the
scripts.

## Things to know

- `World.luau` must set `regionSize` above 0, even though the types mark it optional and the
  world has one biome.
- A setting in a biome script must not set `biome`.
- `Terrain.surface` needs a traced height and fails with `surface takes a traced height` on a
  constant one. A setting counts as traced.
- A biome must give bricks (`cover`, `tone`, `shape` and `surface`), even one whose ground is
  out of reach. Without them it fails with `<Name> gives no bricks`.
- Cover colors must be `Color { 0xRRGGBB }`. There is no `Covers.luau`, `registerCovers`,
  `land` or `landShare`: scripts that use them fail.
- Saved scripts that fail to load or check are dropped, and the world loads the default
  terrain:
  `The world's saved terrain scripts did not validate (...); using default terrain scripts.`
- The sea isn't part of the terrain scripts: it's the world's environment water, at its own
  height. Ground at height `0` sits at sea level, which is why the meadow above starts at
  1000.
- A world saved from a server to a player's own computer has no terrain data at all, so loading
  or uploading that copy gives the default terrain.

## Biomes in mods

A mod can't ship a biome yet. Its `assets/` folder only picks up prefabs, and terrain scripts
put there are skipped without a message. Until that changes, a biome lives in each world that
uses it.
