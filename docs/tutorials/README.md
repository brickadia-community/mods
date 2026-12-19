# Tutorials

Step-by-step guides that each build one small, complete mod. Every example mod is in the
repo's [`examples/`](https://github.com/brickadia-community/mods/tree/main/examples) folder,
so you can read the finished code next to the page.

| Tutorial | What you build | What it covers |
|---|---|---|
| [Intro to Brickadia Luau](intro-luau.md) | Example Chat Commands, a mod with `/where`, `/roll`, and `/count` | running Luau from chat with `$`, `ctx`, reading and changing bricks, timers, hooks, a helpers file, and `Content.ChatCommand` |
| [Make a gate](gate.md) | Array Average, an exec gate | components, fields and ports, tooltips, an Array Var Ref input, Exec Out and Failed, and the server handler |
| [Make a weapon](teleport-gun.md) | Teleport Gun | copying a shipped weapon, its projectile and state machine, the Fired hook, traces, and teleporting safely |

Each tutorial starts by [creating a mod](../modding/create-a-mod.md), which makes the mod's
folder and files for you. [Mod layout](../modding/layout.md) explains what each file
is. The game's own API reference, described in [The game's API docs](../modding/api-docs.md),
lists every function these pages use.

## Install an example

`tools/install.py` installs an example by its folder name. Run it from inside the clone:

```sh
python3 tools/install.py <path to Saved/Mods> example_gate
```

See [Install mods](../installing.md) for where `Saved/Mods` is. A world loads only the mods it
lists, so add the mod to your world too ([Worlds and mods](../modding/worlds.md)), then load
the world.
