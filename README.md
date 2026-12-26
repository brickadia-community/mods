# Brickadia Community Mods

Luau mods for Brickadia servers, with their source and docs:

| Icon | Mod | Description | Share code |
|---|---|---|---|
| <img src="mods/json/icon.jpg" width="48" alt=""> | [`json`](mods/json/) | JSON as gates and Lua: JavaScript's parse and stringify, and jq queries | `v9e-c70-a0p`: View [In-Game](steam://run/2199420//?galleryMod=v9e-c70-a0p) or in the [Gallery](https://brickadia.com/gallery/v9e-c70-a0p) |
| <img src="mods/lib_bignum/icon.jpg" width="48" alt=""> | [`lib_bignum`](mods/lib_bignum/) | Numbers of any size as gates and Lua: exact integers and decimals, a fast approximate type, idle game helpers, and display formats like 1.23M | `g0g-z7z-m5x`: View [In-Game](steam://run/2199420//?galleryMod=g0g-z7z-m5x) or in the [Gallery](https://brickadia.com/gallery/g0g-z7z-m5x) |
| <img src="mods/lib_canvas/icon.jpg" width="48" alt=""> | [`lib_canvas`](mods/lib_canvas/) | A resizable pixel display component with a Canvas-style drawing API for logic gates and Lua | `k91-f19-71r`: View [In-Game](steam://run/2199420//?galleryMod=k91-f19-71r) or in the [Gallery](https://brickadia.com/gallery/k91-f19-71r) |
| <img src="mods/lib_crypto/icon.jpg" width="48" alt=""> | [`lib_crypto`](mods/lib_crypto/) | Hashes, MACs, key derivation, and authenticated encryption | `y4g-a7r-55e`: View [In-Game](steam://run/2199420//?galleryMod=y4g-a7r-55e) or in the [Gallery](https://brickadia.com/gallery/y4g-a7r-55e) |
| <img src="mods/lib_datetime/icon.jpg" width="48" alt=""> | [`lib_datetime`](mods/lib_datetime/) | Dates, every IANA time zone with daylight saving time, ISO 8601 and cron schedules, with a Cron Trigger gate | `430-u8z-31z`: View [In-Game](steam://run/2199420//?galleryMod=430-u8z-31z) or in the [Gallery](https://brickadia.com/gallery/430-u8z-31z) |
| <img src="mods/lib_helpers/icon.jpg" width="48" alt=""> | [`lib_helpers`](mods/lib_helpers/) | General-purpose Luau helpers: a shared time budget, per-owner quotas, safe field text, input coercion, logging, and a logic gate kit | `82r-12p-86a`: View [In-Game](steam://run/2199420//?galleryMod=82r-12p-86a) or in the [Gallery](https://brickadia.com/gallery/82r-12p-86a) |
| <img src="mods/lib_id/icon.jpg" width="48" alt=""> | [`lib_id`](mods/lib_id/) | UUIDs and ULIDs for logic gates and Luau | `24u-c6z-s8h`: View [In-Game](steam://run/2199420//?galleryMod=24u-c6z-s8h) or in the [Gallery](https://brickadia.com/gallery/24u-c6z-s8h) |
| <img src="mods/lib_ik/icon.jpg" width="48" alt=""> | [`lib_ik`](mods/lib_ik/) | Walking robots and vehicles with inverse kinematics as gates and Lua, with walkers to drive and build on | `v5v-b5d-69s`: View [In-Game](steam://run/2199420//?galleryMod=v5v-b5d-69s) or in the [Gallery](https://brickadia.com/gallery/v5v-b5d-69s) |
| <img src="mods/lib_pack/icon.jpg" width="48" alt=""> | [`lib_pack`](mods/lib_pack/) | Compression and compact encodings: DEFLATE, zlib, gzip, MessagePack, CBOR, and Z85, with gates that pack text, Array Vars and Map Vars | `b3n-c5t-m5x`: View [In-Game](steam://run/2199420//?galleryMod=b3n-c5t-m5x) or in the [Gallery](https://brickadia.com/gallery/b3n-c5t-m5x) |
| <img src="mods/regex/icon.jpg" width="48" alt=""> | [`regex`](mods/regex/) | JavaScript regular expressions as gates and Lua | `d36-h98-m63`: View [In-Game](steam://run/2199420//?galleryMod=d36-h98-m63) or in the [Gallery](https://brickadia.com/gallery/d36-h98-m63) |
| <img src="mods/sql/icon.jpg" width="48" alt=""> | [`sql`](mods/sql/) | A small SQL database whose rows live in Map Var bricks | `p87-u7k-c2f`: View [In-Game](steam://run/2199420//?galleryMod=p87-u7k-c2f) or in the [Gallery](https://brickadia.com/gallery/p87-u7k-c2f) |
| <img src="mods/train_signals/icon.jpg" width="48" alt=""> | [`train_signals`](mods/train_signals/) | Block based train signaling and routing inspired by Factorio. Includes Rail Signal, Chain Signal, and Station gates, and logic gate driven train controllers | `213-t41-h6a`: View [In-Game](steam://run/2199420//?galleryMod=213-t41-h6a) or in the [Gallery](https://brickadia.com/gallery/213-t41-h6a) |

Docs, the API reference for each mod, and a guide to writing your own:
<https://mods.brickadia.dev>

[`examples/`](examples/) holds the small example mods that the docs' tutorials build (chat
commands, a gate, and a weapon). They are for reading and copying. `tools/install.py` installs
one by its folder name, and `--all` leaves them out.

## Install

Install the mods in-game: use a mod's In-Game link in the table above, or search the in-game
mod gallery for its share code. To run them from source instead, clone the repo:

```sh
git clone https://github.com/brickadia-community/mods.git
```

The game only loads mods that sit directly in its `Saved/Mods` folder, so link (or copy) the
mods you want there. Linked mods update with `git pull`:

```sh
python3 mods/tools/install.py <path to Saved/Mods> --link lib_canvas regex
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
