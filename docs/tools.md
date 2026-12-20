# Tools

Scripts in the repo's [`tools/`](https://github.com/brickadia-community/mods/tree/main/tools)
folder. The Python ones need Python 3.9 or later; `brz.mjs` needs Node.js 20 or later.

## Install mods: `install.py`

Links or copies mods from a clone into the game's `Saved/Mods`:

```sh
python3 tools/install.py <path to Saved/Mods> --link lib_canvas regex
python3 tools/install.py <path to Saved/Mods> --update --all
```

[Install mods](installing.md) covers it in full.

## Unpack a packed mod: `brz.mjs`

A packed mod (`.brz`, made by `br.Content.Pack` or downloaded from the gallery) is an archive.
`brz.mjs` lists or unpacks one without starting the game, using
[brs-js](https://github.com/Meshiest/brs-js). Install its one dependency once:

```sh
cd tools
npm install
```

Then:

```sh
node tools/brz.mjs list my_mod.brz
node tools/brz.mjs unpack my_mod.brz            # into ./my_mod next to the .brz
node tools/brz.mjs unpack my_mod.brz out/my_mod
```

`list` prints each file's size and path. `unpack` won't write into a folder that already has
files in it unless you add `--force`. It refuses an archive with a path that would land outside
the output folder, a name Windows can't store, or two paths that differ only in case, and
writes nothing in that case. A downloaded mod is someone else's code: read it before you put
it in `Saved/Mods`.

To unpack in your browser instead, drop the file on [Unpack a mod](unpack.md), which lists the
files and gives you a `.zip`. The game's own [`brpack`](#pack-and-unpack-with-the-games-tool-brpack)
does the same and more on Windows. The game packs mods with `br.Content.Pack`; see
[Console commands](modding/commands.md).

## Pack and unpack with the game's tool: `brpack`

The game ships `brpack.exe`, a tool that reads and writes packed mods (`.brz`) and worlds
(`.brdb`) without starting the game. It's Windows only. To find it:

1. In Steam, right-click Brickadia in your library, then choose **Manage > Browse local files**.
   That opens the game folder, by default
   `C:\Program Files (x86)\Steam\steamapps\common\Brickadia`.
2. Open `Brickadia\Binaries\Win64`. `brpack.exe` is there, next to the game's own
   `BrickadiaSteam-Win64-Shipping.exe`.

The commands below assume that folder is on your `PATH`; otherwise, give the full path, such as
`"C:\Program Files (x86)\Steam\steamapps\common\Brickadia\Brickadia\Binaries\Win64\brpack.exe"`.

```sh
brpack list my_mod.brz                          # each file's size, packed size, and path
brpack unpack my_mod.brz -o my_mod
brpack cat my_mod.brz server/server.luau        # print one file
brpack pack Saved/Mods/my_mod --mod -o my_mod.brz
brpack convert my_world.brdb my_world.brz
```

- `pack <folder> --mod` packs a mod and checks its Luau syntax first; `--no-syntax-check` skips
  the check. It keeps `bundle.json`, `define/`, `server/`, the icon, and the screenshot. Like
  `br.Content.Pack`, it leaves out `docs/`, `LICENSES/`, and the other files at the top of the
  folder. `--format brz|brdb` picks the output format, `--level N` the compression level, and
  `--overwrite` or `--no-overwrite` what happens when the output exists.
- `unpack` writes into the folder given with `-o`. `--here` and `--to-folder` choose between the
  current folder and a folder named after the file, and `--overwrite` replaces files that are
  already there.
- A world (`.brdb`) keeps every save as a revision. `brpack list my_world.brdb --revisions`
  lists them, and `--revision <id>`, `latest`, or `all` picks which one `list`, `unpack`, `cat`,
  `convert`, and `preview` read.
- `convert` turns a `.brdb` into a `.brz` or back, and takes `--revision` and `--level`.
- `preview <file> -o <image>` saves the preview image stored in a mod or world, if it has one.

### Browse packed files in Explorer

`brpack` can also install an Explorer extension, `brshell.dll` (in the same folder), that opens
`.brz` and `.brdb` files like `.zip` folders:

```sh
brpack shell status
brpack shell install
brpack shell uninstall
```

`install` takes `--context-menu`, and `--dll <path to brshell.dll>` when the DLL isn't next to
`brpack.exe`. The extension changes Windows settings outside the game folder, so run
`shell uninstall` before you delete the game, or to remove it. As with any packed mod, read
someone else's code before you put it in `Saved/Mods`.

## Build the docs: `gather_docs.py`

Copies each mod's `docs/` folder into this book and fills in the Mods section of the sidebar;
see [Contributing](contributing.md#build-the-docs).
