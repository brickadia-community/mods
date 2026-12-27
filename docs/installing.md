# Install mods

Install the mods in-game. A mod that needs another mod lists it under "Needs" on its page;
install both. Then add the mods to your world: see [Use a mod in a world](#use-a-mod-in-a-world).

## Install from source

To work on the mods, or to run a copy you changed, clone the repo anywhere:

```sh
git clone https://github.com/brickadia-community/mods.git
```

The game loads mods only from folders directly inside its `Saved/Mods` folder; it doesn't
search subfolders. So each mod you want goes into `Saved/Mods`, either as a link to its folder
in the clone (a `git pull` then updates it in place) or as a copy.

Where `Saved` is:

| Where | `Saved` folder |
|---|---|
| Windows client | `%LOCALAPPDATA%\Brickadia\Saved` |
| Dedicated server | `Saved` inside the server's folder |
| [omegga](https://omegga.brickadia.dev) server | `data/Saved` inside the omegga folder |

### Link or copy mods

`tools/install.py` puts mods from the clone into `Saved/Mods`. Run it from inside the clone:

```sh
cd mods
python3 tools/install.py <path to Saved/Mods> --link lib_canvas regex
python3 tools/install.py <path to Saved/Mods> --link --all
```

- With `--link`, each mod becomes a link to its folder in the clone. On Windows that's a
  symlink, or a junction if your account can't make symlinks (junctions need no admin rights).
  The game loads mods through both.
- Without `--link`, it copies each mod's folder whole.
- `--all` installs every library in `mods/`. The example mods in `examples/` are installed by
  name, such as `example_gate`.
- It won't replace something that's already there unless you pass `--update`. With
  `--update`, it replaces only a link to this clone's copy, or a folder whose `bundle.json` has
  the same `modId`, so a different mod that happens to share the name is never overwritten.
- `--update` keeps the fields of a copy's `bundle.json` that the repo doesn't set, such as the
  gallery's id, and replaces everything else with the repo's. The old copy stays in place until
  the new one is complete.
- A mod that needs another mod lists it under "Needs" on its page. Install both.

By hand, link the folder (`mklink /J Saved\Mods\lib_canvas mods\mods\lib_canvas` on Windows,
`ln -s "$PWD/mods/mods/lib_canvas" Saved/Mods/lib_canvas` elsewhere) or copy it. The clone is
named `mods`, and the mods sit in its own `mods/` folder.

### Update mods from source

Linked mods update with the clone:

```sh
cd mods
git pull
```

Copied mods need copying again:

```sh
python3 tools/install.py <path to Saved/Mods> --update lib_canvas regex
```

A running server picks up changed scripts with `br.Content.Reload`. A changed definition, such
as a new gate or a new port, needs the world loaded again. See
[Console commands](modding/commands.md).

## Use a mod in a world

Having a mod in `Saved/Mods` doesn't turn it on everywhere: a world loads only the mods it
lists as dependencies. See [Worlds and mods](modding/worlds.md).

## Check that mods work

The mods in this repo come with tests. With lib_helpers in the world, send this in chat to run
the tests of every mod the world has loaded:

```luau
$ require("@lib_helpers/server/api").testAll()
```

Or one mod's, by its id:

```luau
$ require("@lib_helpers/server/api").test("json")
```

Each mod gives a line, `<mod>: N passed, 0 failed`, and lists any failures under it.
Running Luau from chat needs the Lua permission. See
[Test mods](modding/testing.md#run-them-from-chat).
