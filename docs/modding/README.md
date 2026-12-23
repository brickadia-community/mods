# Write mods

A Brickadia mod is a folder of Luau scripts and a `bundle.json`. It runs on the server in two
stages:

- the **define** stage (`define/define.luau`) declares content: bricks, components (gates),
  weapons, game rules, and more;
- the **server** stage (`server/server.luau`) is the runtime: hooks on players, characters
  and rounds, and the handlers that make your components work.

Read these before your first mod:

- [Set up Luau](luau-setup.md): the VS Code extension that knows the game's API, and a type check for
  the command line.
- [The define and server stages](stages.md): what runs when, and how the two stages connect.
- [Mod layout](layout.md): the files, `bundle.json`, content ids and dependencies.
- [Use other mods](dependencies.md): depend on a mod and use its gates, content and Lua
  functions, with recipes to paste.
- [Share code between mods](sharing-code.md): how mods require each other's modules, and
  how to write a library.
- [Console commands](commands.md): create, pack, unpack, and hot reload mods.
- [The game's API docs](api-docs.md): where the game keeps its Luau type definitions and HTML
  reference, and how to point an editor at them.
- [Use the remote console](remote-console.md): send commands and Luau to your running game from a terminal.
- [Worlds and mods](worlds.md): how a world says which mods it needs, and what it keeps a copy of.
- [Make a game mode](gamemodes.md): the game's own rules, the mode's files, rounds, teams, and balance.
- [Items, bots, and effects](gameplay.md): hotbars, clicks, projectiles, loose bricks, bots, damage,
  sounds, and text on the screen.
- [Change the terrain](terrain.md): find, dig, paint, and flatten the ground of a running world.
- [Add a terrain biome](biomes.md): terrain scripts, and how to ship them in a mod.
- [Things to know](gotchas.md): behavior that isn't obvious from the API docs.
- [Test mods](testing.md): type checks, hot reloads and test scripts.

The mods in this repo are working examples. `lib_canvas` shows components with wire ports and
a Lua API other mods call; `regex` and `sql` show array and map wires.

To learn by building, the [Tutorials](../tutorials/README.md) walk through a chat commands
mod, a gate, and a weapon, step by step.
