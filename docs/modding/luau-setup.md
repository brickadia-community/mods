# Set up Luau

Mods are written in [Luau](https://luau.org), the typed Lua dialect the game runs. The **Brickadia Luau**
extension for VS Code knows the game's API. It completes names, shows the game's docs when you hover, and
marks mistakes: a misspelled function, a define-stage call in a server script, or a content id such as
`"base:weapons/pistol"` that doesn't exist.

## Install the extension

1. Start Brickadia once. It writes its type definitions to `Saved/Mods/.types/`.
   [Install mods](../installing.md) says where `Saved` is (on Windows,
   `%LOCALAPPDATA%\Brickadia\Saved`).
2. In VS Code, install
   [**Brickadia Luau**](https://marketplace.visualstudio.com/items?itemName=brickadia.brickadia-luau)
   (`brickadia.brickadia-luau`) from the Extensions panel.
3. Open your mod's folder, or all of `Saved/Mods`.

Hovering `Content` in a define script, or a hook in a server script, should now show the game's docs.

If you also have JohnnyMorganz's Luau Language Server extension, disable it for this workspace, or you get
each mistake twice.

For an editor without the VS Code Marketplace, the
[releases page](https://github.com/Brickadia/luau-lsp/releases) has the extension as a `.vsix` file, and the
language server by itself for Windows and Linux.

## Point it at the types

The extension finds `.types/` by itself in the folder you open and the ones above it. When your mods live
somewhere else, such as a clone of this repo linked into `Saved/Mods`, say where the types are in the
workspace's `.vscode/settings.json`:

```json
{
    "brickadia-luau.types.definitionFiles": {
        "@brickadia": "C:/Users/you/AppData/Local/Brickadia/Saved/Mods/.types/Brickadia.d.luau"
    },
    "brickadia-luau.types.contentDefinitionFiles": {
        "@content": "C:/Users/you/AppData/Local/Brickadia/Saved/Mods/.types/BrickadiaContent.d.luau"
    },
    "brickadia-luau.types.terrainDefinitionFiles": {
        "@terrain": "C:/Users/you/AppData/Local/Brickadia/Saved/Mods/.types/BrickadiaTerrain.d.luau"
    },
    "brickadia-luau.types.documentationFiles": [
        "C:/Users/you/AppData/Local/Brickadia/Saved/Mods/.types/BrickadiaDocs.json"
    ]
}
```

- `definitionFiles` is for the server stage: `server/`, and everything that isn't below.
- `contentDefinitionFiles` is for the define stage: `define/`.
- `terrainDefinitionFiles` is for [terrain scripts](biomes.md): `assets/`.
- `documentationFiles` adds the text you see when you hover.

The game writes these files again each time it starts, so they always match the version you play.
[The game's API docs](api-docs.md) says what each one is.

If you set this up before the extension was on the Marketplace, its settings started with `luau-lsp.`.
Change that to `brickadia-luau.`.

## Require another mod

The language server doesn't look up `require("@my_lib/server/api")` in other mods' folders by itself, and
says `Unknown require`. Tell it where the other mod is, in a file named `.luaurc` in your mod's folder:

```json
{ "aliases": { "my_lib": "../my_lib" } }
```

The path starts from the folder that `.luaurc` is in. The game doesn't need this file, and leaves it out of a
packed mod. The other mod has to be there as a folder, so [unpack](../unpack.md) a downloaded one first:
click **Make an editable copy** in the mods list.

Restart your editor, or its Luau language server, after you change `.luaurc` or add the other mod's folder. In
VS Code, open the command palette and run **Developer: Reload Window**.

This is also how your editor learns the types of that mod's functions. See
[Types from another file](sharing-code.md#types-from-another-file).

## Autocomplete component fields

VS Code can suggest the fields of a [component you define](stages.md) in your server script, and underline
typos. For that, write the id and the fields directly in the `Define` call:

```luau
--!strict
-- define/define.luau
Content.Component.Define("my_mod:garage_door", {
    interactable = true,
    fields = {
        { name = "Locked", type = "boolean", default = false },
        { name = "LastUser", type = "Character", visible = false },
    },
})
```

The component also gets a type, derived from the last part of its id: `my_mod:garage_door` becomes
`GarageDoor`. Use it in your own functions:

```luau
--!strict
-- server/server.luau
local Door = assert(Content.Component.Get("my_mod:garage_door"))

local function use(door: GarageDoor, by: Character?)
    if not door.Locked then
        door.LastUser = by
    end
end

Door.Interact:Observe(function(ev)
    use(ev.component, ev.character)
end)
```

If the fields come from a variable, a function, or another file, the type is there, but its fields aren't
suggested. If the id comes from a variable, there is no type.

## Check a mod from the command line

The language server also checks a whole mod without an editor. Download it from the
[releases page](https://github.com/Brickadia/luau-lsp/releases), and run it in the mod's folder:

```sh
cd Saved/Mods/my_mod
brickadia-luau-lsp analyze .
```

It prints one line per problem, such as `server/server.luau(14,1): TypeError: ...`. If the mod isn't inside
`Saved/Mods`, say where the types are:

```sh
brickadia-luau-lsp analyze \
  --definitions @brickadia=<Saved>/Mods/.types/Brickadia.d.luau \
  --content-definitions @content=<Saved>/Mods/.types/BrickadiaContent.d.luau \
  --terrain-definitions @terrain=<Saved>/Mods/.types/BrickadiaTerrain.d.luau \
  .
```

It learns your mod's content ids from its define scripts, and only sees an id that is written as a string in
the `Define`, `Copy`, or `Derive` call itself. An id passed in a variable
(`local GUN = "my_mod:teleport_gun"`) isn't found, so a lookup of it is an error
(`Unknown Weapon 'my_mod:teleport_gun'`).

## Next

- [Mod layout](layout.md): the files a mod needs.
- [Console commands](commands.md): creating, reloading, and packing a mod in game.
- [Test mods](testing.md): checking a mod before you share it.
