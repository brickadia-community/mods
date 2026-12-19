# Set up Luau

Mods are written in [Luau](https://luau.org), the typed Lua dialect the game runs. Brickadia
keeps its own fork of the Luau language server,
[Brickadia/luau-lsp](https://github.com/Brickadia/luau-lsp), which knows the game's API: it
loads the game's type definitions, checks `define/` scripts against the define stage's API and
everything else against the server stage's, and checks content ids such as
`"base:weapons/pistol"` against the ids the game knows. The steps below set it up in VS Code.

## Where the game keeps its types

The game ships its API as Luau type definitions, in two copies. One is in `Brickadia/Luau/`
inside the game's install folder, and a dedicated server install has the same folder. The
other is `Saved/Mods/.types/`: each time the game or a server starts, it writes the same files
there, plus `BrickadiaContentIndex.json`, the game's built-in asset ids and where its own
packages are. [The game's API docs](api-docs.md) says where the install folder is and what
each file is.

Use the `.types/` copy: it always matches the game you test on.
[Install mods](../installing.md) says where `Saved` is (on Windows,
`%LOCALAPPDATA%\Brickadia\Saved`).

## Install the language server

The fork has no published releases, so build it from source. You need git, CMake, a C++
compiler (Visual Studio 2022 with the C++ workload on Windows), and PowerShell 7 (`pwsh`).

```sh
git clone --recurse-submodules -b brickadia https://github.com/Brickadia/luau-lsp.git
cd luau-lsp
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release
cmake --build build --target Luau.LanguageServer.CLI --config Release
```

That builds `build/Release/luau-lsp.exe` on Windows (`build/luau-lsp` elsewhere). Then pack the
VS Code extension around it and install it:

```sh
pwsh editors/code/scripts/build.ps1 -Server build/Release/luau-lsp.exe -Package
code --install-extension editors/code/luau-lsp-<version>-<platform>.vsix
```

The build script prints the `.vsix` file's name. On Windows, run it from PowerShell or a
command prompt, not Git Bash: Git Bash's `tar` can't unpack the files the script downloads.
If you have JohnnyMorganz's Luau Language Server extension installed, disable it, so only one
of the two runs.

## Point it at the types

The extension looks for the types itself. It searches the folder you open in VS Code and up to
three folders above it for `.types/` or `Luau/`. So if you open a mod folder inside
`Saved/Mods` (or `Saved/Mods` itself), it finds `Saved/Mods/.types/` with no settings at all.

When your mods live somewhere else, such as a clone of this repo linked into `Saved/Mods`,
tell it where the types are in the workspace's `.vscode/settings.json`:

```json
{
    "luau-lsp.types.definitionFiles": {
        "@brickadia": "C:/Users/you/AppData/Local/Brickadia/Saved/Mods/.types/Brickadia.d.luau"
    },
    "luau-lsp.types.contentDefinitionFiles": {
        "@content": "C:/Users/you/AppData/Local/Brickadia/Saved/Mods/.types/BrickadiaContent.d.luau"
    },
    "luau-lsp.types.documentationFiles": [
        "C:/Users/you/AppData/Local/Brickadia/Saved/Mods/.types/BrickadiaDocs.json"
    ]
}
```

- `definitionFiles` types the server stage (`server/` and everything outside `define/`).
- `contentDefinitionFiles` types the define stage (`define/`). Each set of scripts sees only
  its own stage's globals, as in the game.
- `documentationFiles` adds the hover text.

Hovering `Content` in a define script, or a hook in a server script, should now show the
game's docs.

## Check a mod from the command line

The same binary type checks without an editor:

```sh
luau-lsp analyze \
  --definitions @brickadia=<Saved>/Mods/.types/Brickadia.d.luau \
  --content-definitions @content=<Saved>/Mods/.types/BrickadiaContent.d.luau \
  path/to/my_mod
```

It prints one line per problem, such as
`my_mod/server/server.luau(14,1): TypeError: ...`. The language server learns your mod's
content ids by reading its define scripts and those of the mods it depends on. It only sees an
id written as a string in the `Define`, `Copy`, or `Derive` call itself: an id passed in a
variable (`local GUN = "my_mod:teleport_gun"`) isn't found, so a lookup of it is an error
(`Unknown Weapon 'my_mod:teleport_gun'`).

## Next

- [Mod layout](layout.md): the files a mod needs.
- [Console commands](commands.md): creating, reloading and packing a mod in game.
- [Test mods](testing.md): checking a mod before you share it.
