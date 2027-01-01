# Console commands

Run these in the server console (omegga passes console lines through, and the
[remote console](remote-console.md) works too).

| Command | What it does |
|---|---|
| `br.Content.New <folder>` | Creates a new mod in `Saved/Mods/<folder>`, with the folder name as its `modId`, depending on `base`: a `bundle.json`, a `define/define.luau` holding a commented-out example, and a `server/server.luau` with no code. |
| `br.Content.Pack <folder>` | Packs `Saved/Mods/<folder>` into `Saved/Mods/<modId>.brz`. Fails if the archive already exists, or if the mod's define stage fails. |
| `br.Content.Unpack <name>` | Extracts `Saved/Mods/<name>.brz` into `Saved/Mods/<name>`. Fails if the folder already exists. |
| `br.Content.Reload` | Runs the define stage again and reloads the active mods' changed scripts. |
| `br.World.Load <world>` | Loads a world, and with it the mods it needs. |
| `br.Lua.Execute <code>` | Runs Luau on the server and prints the result to the log. |
| `br.Lua.ExecuteScript <file>` | Runs a script file from `Saved/Luau/`. |
| `br.World.SaveAs <world>` | Saves the current world under a new name (no `.brdb`: the game adds it). |

## What a pack contains

`br.Content.Pack` takes `bundle.json`, `icon.jpg`, `screenshot.jpg`, and every file under `define/`,
`server/`, `shared/`, `assets/`, `gamemode/`, `client/`, and `sim/`, at any depth, whatever the extension,
dot-files included. Everything else at the top of the folder is left out: `.git/`, `docs/`, `tools/`, a
README, a license file, a root-level `.luau`. To send a license along, put it in a comment in the code. A `.git`
folder nested inside `server/` would go in, so keep repos at the top.

The game's [`brpack`](../tools.md#pack-and-unpack-with-the-games-tool-brpack) tool packs and
unpacks mods outside the game.

## Hot reload or world load

- A change to a script's code: `br.Content.Reload`. Only changed files run again. An unchanged
  module keeps its state, but loses its scheduled tasks. When other loaded mods depend on the
  changed mod, all of its modules and all of theirs run again instead.
- A new definition, a new field or a new port: load the world again (`br.World.Load`). Players on the
  server are brought back in by themselves, after about 3 seconds.
- A change to the mod's `gamemode/` folder or terrain scripts: put it into the world too, since
  [a world keeps its own copy](worlds.md#what-a-world-keeps-of-its-own).

## Log lines to look for

| Line | Means |
|---|---|
| `Content packages in load order: base, ...` | the mods the world loaded |
| `Packed <modId> <version> into ... (N files).` | a pack worked |
| `Could not activate packages <folders> for <map>, so it has base content only: <reason>` | a define-stage error while loading a world: the world loads with no mods |
| `Content reload failed: <reason>` or `Content reload aborted: <reason>` | `br.Content.Reload` stopped, for the reason given |
| `Content reload aborted: GameRule <id> changed its field schema layout, which requires a map reload.` | a game rule's fields changed: load the world again |
| `LogBRScript: Error: [<modId>] <file>:<line>: <message>` | a Lua error in a mod's server stage |
| `LogBRTerrainScript: Error: ...` | a terrain script that doesn't work, so the world has the default terrain ([why](biomes.md#things-to-know)) |
| `World requires missing mod(s): ...` | a world needs a mod that isn't in `Saved/Mods` (or whose `bundle.json` the game dropped, see [Dependencies](layout.md#dependencies)) |
| `World requires incompatible mod version(s): <mod> (requires <range>, installed <version>)` | a world, or a mod it loads, needs a version outside the range |
| `Mod configuration error while loading world: ...` | a `Blocked` mod is active, or an `Optional` one is active with a version outside the range |

The two `World requires` lines end with `Pass -AllowMissingMods to force load without them.`:
that [launch option](../starting.md#launch-options) loads the world anyway, without those mods.
