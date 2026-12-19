# Brickadia Community Mods

Luau mods for Brickadia servers, with their source and docs:

| Icon | Mod | Description |
|---|---|---|
| <img src="mods/lib_bignum/icon.jpg" width="48" alt=""> | [`lib_bignum`](mods/lib_bignum/) | Numbers of any size as gates and Lua: exact integers and decimals, a fast approximate type, idle game helpers, and display formats like 1.23M |
| <img src="mods/lib_helpers/icon.jpg" width="48" alt=""> | [`lib_helpers`](mods/lib_helpers/) | General-purpose Luau helpers: a shared time budget, per-owner quotas, safe field text, input coercion, logging, and a logic gate kit |

Docs, the API reference for each mod, and a guide to writing your own:
<https://mods.brickadia.dev>

[`examples/`](examples/) holds the small example mods that the docs' tutorials build (chat
commands, a gate, and a weapon). They are for reading and copying. `tools/install.py` installs
one by its folder name, and `--all` leaves them out.

## Install

Install the mods in-game. To run them from source instead, clone the repo:

```sh
git clone https://github.com/brickadia-community/mods.git
```

The game only loads mods that sit directly in its `Saved/Mods` folder, so link (or copy) the
mods you want there. Linked mods update with `git pull`:

```sh
python3 mods/tools/install.py <path to Saved/Mods> --link lib_helpers
```

See [Install mods](docs/installing.md) for where `Saved/Mods` is and how to update.

## Unpack a packed mod

The game ships `brpack.exe` in `Brickadia\Binaries\Win64` (in Steam: **Manage > Browse local
files**), which lists, unpacks, and packs `.brz` files:

```sh
brpack unpack my_mod.brz -o my_mod
```

Without the game, or off Windows, `tools/brz.mjs` does the same (run `npm install` in `tools/`
once):

```sh
node tools/brz.mjs unpack my_mod.brz
```

See [Tools](docs/tools.md#pack-and-unpack-with-the-games-tool-brpack).

## Build the docs

```sh
python3 tools/gather_docs.py
mdbook serve
```

The source code here is written mostly by AI, and much of it is a translation of existing
code written by people, based on published standards.

See [Contributing](docs/contributing.md) for adding a mod.

## License

Everything here (code, docs, and images) is under the [MIT License](LICENSE). You may copy,
change, and share it, including in your own mods, as long as you keep the license notice with
what you copy.

These parts have their own licenses:

- The Glacial Indifference font in `docs/assets/fonts/` is under the SIL Open Font License 1.1
  ([OFL.txt](docs/assets/fonts/OFL.txt)).
- Some mod icons and screenshots use [Font Awesome Free](https://fontawesome.com) icons
  (CC BY 4.0); each such mod credits them in its `docs/README.md`.
- Some mods hold code or data from other projects. Each mod credits them in the Credits
  section of its `docs/README.md`, and keeps the license texts they need in its `LICENSES/`
  folder.
