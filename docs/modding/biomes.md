# Add a terrain biome

Terrain is made by **terrain scripts**. A **biome** is one kind of ground: a script under `biomes/`
that says how high the ground is, what shape it has, which bricks cover it, and what grows there.
`world.luau` lists the biomes the world uses and lays them out across the map.

There are two ways to use your own:

- [Ship them in a mod](#ship-terrain-in-a-mod). Players then pick your terrain in Terrain Settings.
- [Edit one world's scripts](#edit-a-worlds-scripts).

The terrain API is typed in `BrickadiaTerrain.d.luau`, and the game's HTML reference has a tab
for it (see [The game's API docs](api-docs.md)). This page covers what those don't say. To dig or paint
the ground of a running world, see [Change the terrain](terrain.md).

For more examples, [Devlog #9 - Large Scale Terrain Generation](https://brickadia.com/blog/devlog-9-large-scale-terrain-generation/)
on the Brickadia blog shows a `Dunes` biome script, custom biomes made by testers, and
custom biomes blending into the default desert.

## Script files

```
world.luau            Terrain.registerWorld: the biomes, their layout, shared covers
biomes/<name>.luau    Terrain.registerBiome: one biome per file
```

`world.luau` calls `Terrain.registerWorld` with:

- `biomes`: the names of the active biomes, in order. `Terrain.biome.<Name>` is a biome's
  zero-based index in this list. It can also be a function that receives every biome found
  under `biomes/` (`name`, `label`, `defaultEnabled`, and more) and returns the names to use.
- `layout`: a function of the point `p` that returns the biome candidates there, each
  `{ biome = ..., weight = ..., region = ... }`. `Terrain.regions` spreads several biomes over
  the map as blended regions.
- `regionSize`: the approximate diameter of a biome region, in centimeters. It has to be above 0,
  also with one biome.
- `covers`: the covers every biome can use, each a list of 1 to 8 colors written
  `Color { 0xRRGGBB }`. Listing a color more than once makes it more common.

Each biome script calls `Terrain.registerBiome` with:

- `name`: the biome's name, which is what `world.luau` lists.
- `label` and `color`: its name and map color in the Terrain Settings menu.
- `defaultEnabled`: `false` starts it switched off in a new world (the default is `true`).
- `unresolved`: `{ amplitude, wavelength }` pairs that say how much fine detail there can be between
  two coarse samples of the ground. Required; a smooth biome passes `{}`.
- `biome`: a function of the point `p` (a `TerrainVec3` in centimeters) that returns the
  ground: `height` above sea level, `distance` (the signed distance to the surface, negative
  inside the ground), and `bricks`. Ground with crags or overhangs also returns `low` and `high`, the
  lowest and highest that its surface can be. `masks` are named areas for its foliage.
- `covers`, `foliage`, and `prefabs` (optional): covers of its own, and what grows on it.

`Terrain.cover.<Name>` is the id of a cover from `world.luau`'s or the biome's `covers`.

## Write a biome

This set of two scripts makes a world of low, grassy hills: grass on top, dirt below it, then stone.

### Write world.luau

```luau
--!strict

Terrain.registerWorld({
    biomes = { "Meadow" },
    regionSize = 100000,
    covers = {
        Grass = { Color({ 0x3A7F3A }) },
        Dirt = { Color({ 0x6B4A2F }) },
        Stone = { Color({ 0x7A7A7A }) },
    },
    layout = function(p: TerrainVec3)
        return { { biome = Terrain.biome.Meadow, weight = 1, region = p.xy } }
    end,
})
```

### Write biomes/meadow.luau

```luau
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
    color = Color({ 0x3A7F3A }),
    unresolved = {},
    biome = function(p: TerrainVec3): TerrainBiomeOutput
        local height = HEIGHT + 60 * Terrain.noise(3000):at(p.xy)
        local depth = Terrain.surface(height) - p.z
        return {
            height = height,
            distance = Terrain.crags(p, height, 0),
            bricks = if depth < 56 and not Terrain.bare()
                then Terrain.coverOnly(cover.Grass)
                elseif depth < 200 then Terrain.coverOnly(cover.Dirt)
                else Terrain.coverOnly(cover.Stone),
        }
    end,
})
```

- `Terrain.noise(3000):at(p.xy)` goes smoothly between -1 and 1 over the map, so these hills are up to
  60 centimeters high or low, and about 30 meters apart.
- `Terrain.surface(height)` turns the height into a world Z, so `depth` is how far a point is
  below the top of the ground.
- `Terrain.bare()` is `true` on steep bare rock, so grass covers the top 56 centimeters everywhere
  else. Dirt goes down to 200, and stone below that.
- `Terrain.crags(p, height, 0)` is the distance to ground at that height, with no crags.
- `Terrain.coverOnly` makes plain bricks of one cover. `Terrain.bricks` sets their roughness,
  grain, blockiness, and step too, and `Terrain.tuft` and `Terrain.sunk` make tufts and
  sunken patches.

### Add the biome to a world

To keep a world's other biomes, put `biomes/meadow.luau` next to them and add `"Meadow"` to
the `biomes` list in its `world.luau`. Then check its `layout` function: that decides where
each biome appears, by its index in `Terrain.biome`. If `world.luau` already has covers named
`Grass`, `Dirt`, and `Stone`, the biome uses them and needs no covers of its own.

## Write traced code

The game doesn't run a biome's `biome(p)` once per point. It calls it once, with `p` standing
for every point, and records what the function does into a program that it then runs on
the whole terrain. Most Luau works as usual: arithmetic, comparisons, `and`, `or`, `not`, functions of
your own, and `math` functions such as `math.sin`, `math.sqrt`, `math.floor`, `math.min`, and
`math.clamp`. What depends on `p` has two limits:

- **Use `if` as an expression, not as a statement.** `local h = if x > 0 then a else b` works.
  An `if x > 0 then ... end` block, or a `while` or `repeat` loop, fails with
  `dynamic terrain condition in if/while/repeat statement`.
- **That expression can only pick numbers, vectors, or bricks.** Picking one of your own tables fails
  with `if-expression on tables supports Terrain.bricks and vector tables only`. Pick each number in it
  by itself, or mix them: `a + (b - a) * share`, where `share` is 0 or 1.

What doesn't depend on `p` has no limits, such as building a table of layers in a loop.

There is no `math.random`. For variety, use the noise fields (`Terrain.noise`, `fbm`, `cell`, and
more), `Terrain.hash`, and `Terrain.seed`, the world's seed.

## Share code between scripts

`require` takes a path relative to the script, without `.luau`. In a biome script,
`require("../world")` gives what `world.luau` returns, so shapes that several biomes share can live
there:

```luau
-- world.luau
local World = {}

function World.hill(at: TerrainVec2): number
    return 60 * math.sin(at.x / 900)
end

-- ... Terrain.registerWorld({ ... })

return World
```

Biomes that all return the same `height` and `distance`, and only differ in bricks and foliage, never
have a step or a seam where they meet.

If your server scripts need to know where something is, such as a valley or a path, write its shape
with plain math like `math.sin`. A server script can then work out the same line, which it can't do with
`Terrain.noise`. Keep the two in step: a setting that changes the shape isn't known to the server script.

## Add a setting

`Terrain.setting(key, options)` adds a setting to the Terrain Settings menu and returns the
value set there, or `default`. A changed setting applies when the terrain is generated again
(see [Edit a world's scripts](#edit-a-worlds-scripts)).

- The value is a number, a boolean, or a string, the same type as `default`. A string setting is a
  menu of the choices in `options`.
- `min`, `max`, and `step` bound a number, and `whole = true` keeps it to integers.
- `unit` is `"centimeters"`, `"degrees"`, `"percent"` (stored as `0` to `1`), or
  `"multiplier"`.
- `label` and `tooltip` are what players read.
- `group` puts a world-level setting under a heading, and `biome` puts a setting from
  `world.luau` in a biome's section. A setting declared in a biome script is already in that
  biome's section: don't set `biome` there.
- `enables = true` makes a boolean setting the biome's on/off switch.

## Ship terrain in a mod

Put the scripts in the mod's `assets/` folder:

```
my_mod/
  assets/terrain/world.luau
  assets/terrain/biomes/meadow.luau
```

Then define them as a set in the define stage:

```luau
--!strict
-- define/define.luau
Content.TerrainBiome.Define("my_mod:terrain/meadow", {
    file = "assets/terrain/biomes/meadow.luau",
    displayName = NSLOCTEXT("my_mod", "meadow", "Meadow"),
})
Content.TerrainWorldScript.Define("my_mod:terrain/world", {
    file = "assets/terrain/world.luau",
    displayName = NSLOCTEXT("my_mod", "meadow_world", "Meadow World"),
})
Content.TerrainWorldgenSet.Define("my_mod:terrain/meadows", {
    displayName = NSLOCTEXT("my_mod", "meadows", "Meadows"),
    description = NSLOCTEXT("my_mod", "meadows_about", "Low, grassy hills."),
    worldScript = "my_mod:terrain/world",
    biomes = { "my_mod:terrain/meadow" },
})
```

In a world with that mod, the set is in Terrain Settings under **Set From Mod...**.

A world with [scripts in its own file](#scripts-in-the-world-file) uses those. An update of your mod
doesn't change its ground.

## Edit a world's scripts

1. Load the world as its host and run `br.Terrain.EditScripts`. It copies the world's terrain
   scripts to a temporary folder and opens them in your code editor.
2. Edit the files, or add new ones under `biomes/`.
3. Run `br.Terrain.ApplyPending`, or press **Regenerate** in the Terrain Settings menu. The
   terrain is generated again from the edited scripts and any pending settings.
4. Save the world. The scripts are saved in it.

## Scripts in the world file

A world keeps its scripts at `World/0/Terrain/Scripts/<name>.luau`, with an index of them
in `World/0/Terrain/Scripts/Index.json`:

```json
{ "Modules": ["biomes/meadow", "world"] }
```

- `Modules` lists every script by its path under `Scripts/`, without `.luau`.
- Anything else is rejected as `script index is invalid or exceeds limits`: a bare list, a
  `scripts` key, file names with `.luau`, or objects in the list.
- There is a limit on the number of scripts and on their total size.
- A world whose scripts were never edited has no `Scripts` folder, and uses the
  game's default ones.

Dig and fill edits to the ground are kept elsewhere in `World/0/Terrain/`, apart from the
scripts.

## Things to know

- Look at the log after each change. `LogBRTerrainScript: Display: Traced 1 biome scripts (3 covers)`
  means that it worked. Scripts that fail are dropped, and the world loads the default terrain:
  `The world's saved terrain scripts did not validate (...); using default terrain scripts.` The reason
  is in the brackets, with the file and the line.
- A biome must give `bricks`, even one whose ground is out of reach. Without them it fails with
  `<Name> gives no bricks`.
- `regionSize` missing or 0 fails with `its regionSize is not a finite number over 0`.
- Cover colors must be `Color { 0xRRGGBB }`.
- The sea isn't part of the terrain scripts: it's the world's environment water, at its own
  height. Ground at height `0` sits at sea level, which is why the meadow above starts at
  1000. Ground that is lower than the water anywhere becomes a river or a lake by itself.
- A world saved from a server to a player's own computer has no terrain data at all, so loading
  or uploading that copy gives the default terrain.
