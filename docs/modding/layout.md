# Mod layout

```
my_mod/
  bundle.json           what the mod is: type, id, name, version, dependencies
  define/define.luau    the define stage: Content.<Type>.Define / Copy / Derive / Remove
  define/*.luau         modules required from define.luau
  server/server.luau    the server stage: hooks, game logic, component handlers
  server/*.luau         modules required from server.luau
  shared/*.luau         modules both stages can require
  assets/               prefabs (.brz) and terrain scripts (.luau)
  gamemode/             optional game mode: manifest.json, settings.json, rules/, teams/
  icon.jpg              optional icon, shown with the mod
  screenshot.jpg        optional picture, shown with the mod
```

A mod with a `gamemode/` folder has more to it: see [Make a game mode](gamemodes.md).

Anything else in the folder (a `docs/` folder, a README, tests, or a `tools/` folder with scripts that
make your assets) is ignored by the game and left out when the mod is packed.

## bundle.json

```json
{
    "type": "Mod",
    "modId": "my_mod",
    "name": "My Mod",
    "version": "1.0.0",
    "description": "One sentence on what it does.",
    "dependencies": [
        { "modId": "base", "version": ">=0.4.0" }
    ]
}
```

- `modId` is lowercase letters, digits, and `_` only. It's how worlds and other mods name your
  mod, and the prefix of every content id it defines: a mod can only define ids that start
  with its own `modId` (`my_mod:...`), so changing the `modId` means changing every id too.
- `version` is what a world's dependency range is checked against.
- `dependencies` lists the mods yours needs, with a version range (see
  [Dependencies](#dependencies)). Every mod depends on `base`, the game's own package.

To start a new mod, see [Create a mod](create-a-mod.md): the game makes the folder, this
`bundle.json` and the two stage files. Its `bundle.json` is longer, with fields the game fills in itself (`id`, `authors`, `tags`,
`color`, timestamps); change `name` and `description` and leave the rest. The short form
above is enough for a mod written by hand.

The game has no field for a homepage or a repository. Keys it doesn't know, such as
`"homepage"`, are ignored without a warning, and `br.Content.Pack` keeps them in the packed
`bundle.json`. Put links in the `description` if players should see them.

## Dependencies

For copy-and-paste recipes, see [Use other mods](dependencies.md).

```json
"dependencies": [
    { "modId": "base", "version": ">=0.4.0" },
    { "modId": "my_mod_id", "version": ">=1.0.0", "type": "Required", "order": "After" },
    { "modId": "old_mod", "version": ">=1.0.0", "type": "Blocked", "order": "None" }
]
```

`type` says what the other mod is to yours:

- `Required` (the default): it must be in `Saved/Mods`, with a version in the range. It
  loads whenever yours loads, even when the world doesn't list it.
- `Optional`: yours loads without it. If it is in `Saved/Mods`, it loads only when the world
  or another mod needs it; then its version must be in the range and `order` applies.
- `Blocked`: the two can't load together. A world that needs both fails with
  `my_mod is incompatible with old_mod >=1.0.0, and old_mod 1.0.0 is active.`

`order` says when yours loads: `After` the other mod (the default), `Before` it, or `None`
for no order.

The values are spelled exactly as above. A `type` or `order` with any other value drops your
whole mod without a warning: a world that needs it fails with
`World requires missing mod(s): my_mod`. There is no `"optional": true` field: an entry with
it and no `type` counts as Required.

## Content ids

Content is named `package:path`: `base:weapons/pistol`, `my_mod:gate`. The define stage makes
them; the server stage finds them with `Content.<Type>.Get(id)`.

## The folder name

The game finds a mod by the `modId` in its `bundle.json`, so the folder can have another name,
though matching names keep things simple.

The folder must sit directly in `Saved/Mods`. The game doesn't look in subfolders: with a
mod at `Saved/Mods/my_set/my_mod/`, a world that needs it fails with
`World requires missing mod(s): my_mod`.

`br.Content.Pack` takes the **folder** name and names the archive after the `modId`:
`br.Content.Pack my_folder` writes `Saved/Mods/my_mod.brz`. `br.Content.Unpack` takes the
archive's name (see [Console commands](commands.md)).

## Require other files

`require("./module")` loads a file relative to the one calling it, without `.luau`; `../` goes
up a folder, and a folder with an `init.luau` loads by its folder name. Modules under
`shared/` can be required from both stages.

`require("@other_mod/server/api")` loads a module of another mod, from that mod's folder. The
other mod must be in your `dependencies`, and the game freezes the table you get: see
[Use other mods](dependencies.md) and [Share code between mods](sharing-code.md).
