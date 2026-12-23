# The game's API docs

The game ships its own Luau reference. It has every class, function,
hook, and component, and it always matches the version you play. The pages here cover what it doesn't say.

## In the game's install folder

Brickadia installs to `steamapps/common/Brickadia` in your Steam library (right-click it in
Steam, then **Manage > Browse local files**):

| System | Game folder |
|---|---|
| Windows | `C:\Program Files (x86)\Steam\steamapps\common\Brickadia` |
| Linux | `~/.local/share/Steam/steamapps/common/Brickadia` |

The reference is in `Brickadia/Luau/` inside it, so `steamapps/common/Brickadia/Brickadia/Luau/`.
A dedicated server install has the same `Brickadia/Luau/` folder:

| File | What it is |
|---|---|
| `Web/index.html` | The HTML reference, with tabs for the server runtime, the define stage and terrain scripts. Open it in a browser. |
| `Web/Brickadia.api.json` | The data behind the HTML reference. |
| `Brickadia.d.luau` | Type definitions for the server stage. |
| `BrickadiaContent.d.luau` | Type definitions for the define stage. |
| `BrickadiaTerrain.d.luau` | Type definitions for terrain scripts. |
| `BrickadiaDocs.json` | Doc comments keyed by name, in the format Luau language servers read. |

## Next to your mods

When the game or a server starts, it also writes `Saved/Mods/.types/`: the same definition and docs
files, plus `BrickadiaContentIndex.json`. That file holds the game's built-in asset ids
(bricks, sounds, textures and more), grouped by asset class, and the folder where the game's
own packages are. It doesn't list your mods' ids: the language server reads those from your
mods' define scripts. Point your editor here, since it follows the game's updates.

## Editor setup

The Brickadia Luau extension reads these files and checks your scripts against the right stage.
[Set up Luau](luau-setup.md) covers installing it and pointing it at `Saved/Mods/.types/`.
