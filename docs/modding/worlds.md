# Worlds and mods

A world lists the mods it needs as dependencies in its own `bundle.json`, in the same form as
a mod's (see [Dependencies](layout.md#dependencies)):

```json
{ "modId": "my_mod_id", "version": ">=1.0.0", "type": "Required", "order": "After" }
```

- Loading the world loads those mods and the mods they require, in dependency order, and no
  others. A mod in `Saved/Mods` that neither the world nor a loaded mod needs doesn't run.
- If a mod is missing, the load fails with `World requires missing mod(s): ...`. If its
  `bundle.json` version is outside the range, it fails with
  `World requires incompatible mod version(s): ...`.
- Mods' bricks and gates save with the world, fields included, and load back with their wires.

## What a world keeps of its own

A world file can hold its own copy of what a mod ships, and the world then only uses that copy.
Updating the mod doesn't change these in a world that already has them:

| In the world file | What it is |
|---|---|
| `gamemode/` | The [game mode](gamemodes.md#a-world-keeps-its-own-copy): its settings, teams, and rules |
| `World/0/Terrain/Scripts/` | The [terrain scripts](biomes.md#scripts-in-the-world-file), if the world has its own |
| bricks from prefabs | A prefab that was placed stays as it was |

Scripts, items, weapons, and game rules come from the mod each time the world loads.

So a mod with a mode or terrain of its own has two things to update and publish: the mod and its world.
Make your changes in the world that you published, not in a new one. Its `bundle.json` holds the gallery
id, and without that the gallery takes your update for a new world.

A world file is an archive that [`brpack`](../tools.md#pack-and-unpack-with-the-games-tool-brpack) can
open. The picture in the list of worlds is `screenshot.jpg` at its top, 1280 by 720.

## Loading and saving

- `br.World.Load <world>` brings the players on the server back in by itself, after about 3 seconds.
  You don't have to restart a server for a new version of a world or mod.
- A server first loads its default world. If you send `br.World.Load` too early, the default world comes
  after yours and replaces it. Wait a few seconds after the start, or set the default world. With
  omegga, that is `/w use <world>`.
- The game holds on to the file of the loaded world, so another program can't overwrite it. Save your
  new version under another name and load that.
- The game saves the world by itself now and then, with everything that scripts have placed. See
  [Pieces that were saved](gamemodes.md#pieces-that-were-saved).
