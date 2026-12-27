# Change the terrain

Server scripts can look at a world's terrain, dig and paint it, and put it back. This page is about
the ground of a running world. To make a kind of ground of your own, see
[Add a terrain biome](biomes.md).

`Terrain.world` is the world's terrain, or `nil` in a world without any.

## Find the ground

```luau
--!strict
local DOWN = Vector3(0, 0, -1)

-- the height of the ground at x and y, near a height you know, or nil where it isn't solid
local function groundAt(x: number, y: number, near: number): number?
    local from = Vector3(x, y, near + 100)
    local hit = Game.Raycast(from, DOWN, 900, nil, Enum.TraceTarget.WorldStatic)
    return if hit and hit.terrain then hit.position.z else nil
end
```

- **The ground is only solid near characters**, within about 280 studs, and only a few seconds after
  one gets there. Everywhere else, a ray finds nothing, a brick or bot that you put there falls
  through, and bots find no path.
- `Game.Raycast` can make the ground solid along a ray, for a single check far away. Pass `true` as its
  last argument, `buildCollision`. It holds up the server while it does, so don't use it for many rays.
- `Enum.TraceTarget.WorldStatic` finds the ground and skips players and bricks.
- Trees that grow on the terrain count as terrain: `hit.terrain` is set, and `hit.brick` is `nil`.
  A ray from high up lands on top of a tree, so start one a little above a height you know.
- A ray that starts inside the ground doesn't find the surface below or around it. To tell whether a
  point is buried, look up: there is ground above it, and nothing when you look down.
- A ray takes a `Vector3`. A brick's `position` is a `Vector3i`, and passing that raises
  `Vector3 expected, got Vector3i`.
- `Terrain.world:BiomeAt(position)` works anywhere, solid or not, and so does `FindBiome`, which gives
  a point on the ground of a biome.

Before you spawn anything at a new place, wait until `groundAt` finds the ground. After you teleport
players far away, wait for it there too, or they fall.

## Dig, paint, and flatten

```luau
--!strict
local function dig(at: Vector3, radius: number)
    local brush = TerrainEditor()
    brush.mode = Enum.TerrainEditorMode.Dig
    brush.radius = math.round(radius)
    brush:Apply(at, Vector3(0, 0, 1), Terrain.world)
end

local function paint(at: Vector3, radius: number, color: ByteColor)
    local brush = TerrainEditor()
    brush.mode = Enum.TerrainEditorMode.Paint
    brush.radius = math.round(radius)
    brush.paintColor = color
    brush.surfaceOnly = true
    brush:Apply(at, Vector3(0, 0, 1), Terrain.world)
end
```

- `radius` has to be a whole number, from 32 to 4096. Anything else raises
  `argument #3 must be an integer`.
- The point has to be on the ground. A stroke that lands in a treetop looks as if it did nothing.
- The change takes a moment, up to about half a second, and longer where the ground is still loading.
  Don't measure the ground again, or put something on it, in the same tick.
- Paint takes the closest color of the terrain's palette, not the exact one.

### Flat ground

`Flatten` pulls the ground to a plane, up as well as down. One stroke isn't flat all the way: with a
radius of 200, only the middle 80 units or so are, and the rest slopes off. For a larger flat area, put
several next to each other, half a radius apart:

```luau
--!strict
local function flatten(at: Vector3, radius: number)
    local brush = TerrainEditor()
    brush.mode = Enum.TerrainEditorMode.Flatten
    brush.radius = math.round(radius)
    brush.target = at
    for i = -1, 1 do
        for j = -1, 1 do
            local spot = at + Vector3(i * radius / 2, j * radius / 2, 0)
            brush:Apply(spot, Vector3(0, 0, 1), Terrain.world)
        end
    end
end
```

`target` is a point on the plane. With a tilted normal in place of `Vector3(0, 0, 1)`, the result is a
ramp.

Ground that comes up around a player buries them. Move those who stand where it rises to the top of it,
and leave everyone beside it where they are.

### Trees

A Dig stroke at the foot of a tree takes the whole tree away. A radius of 64 does for a thin trunk. The
oldest trees are up to 45 studs wide at the foot and need a stroke of 200 or more, so look afterward
whether the trunk is still there, and dig again.

### Put it back

```luau
if Terrain.world and Terrain.world.hasEdits then
    Terrain.world:ClearEdits()
end
```

This also brings back trees, and removes what players dug.

## Water, day, and night

- `Environment.water.waterHeight` is one height for the whole world. Ground that is dug below it fills
  with water by itself.
- `Environment.sky` has `timeOfDay` in hours, and `animateTimeOfDay`, `dayLength`, and `nightLength`,
  with the lengths in minutes. Night is from 18 to 6.
- `Environment.ambience.ambienceType` sets the background sound, such as
  `Content.Ambience.Get("BP_AmbienceType_Exterior_NightCrickets")`.
