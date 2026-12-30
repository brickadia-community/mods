# Write mods

A Brickadia mod is a folder of Luau scripts and a `bundle.json`. It runs on the server in two
[stages](stages.md):

- the **define** stage (`define/define.luau`) declares content: bricks, components (gates),
  weapons, game rules, and more;
- the **server** stage (`server/server.luau`) is the runtime: hooks on players, characters,
  and rounds, and the handlers that make your components work.

## Your first mod

1. [Set up Luau](luau-setup.md#install-the-extension): install the VS Code extension that knows
   the game's API.
2. [Create a mod](create-a-mod.md): the game makes the folder and files for you.
3. Follow a tutorial: [chat commands](../tutorials/intro-luau.md), [a gate](../tutorials/gate.md),
   or [a weapon](../tutorials/teleport-gun.md).

The rest of this section is for looking things up when you need them.

## How mods work

- [The define and server stages](stages.md): what runs when, and how the two stages connect.
- [Mod layout](layout.md): the files, `bundle.json`, content ids, and dependencies.
- [Worlds and mods](worlds.md): how a world says which mods it needs, and what it keeps a copy of.
- [Things to know](gotchas.md): behavior that isn't obvious from the API docs.

## Guides

- [Make a game mode](gamemodes.md): the game's own rules, the mode's files, rounds, teams, and balance.
- [Items, bots, and effects](gameplay.md): hotbars, clicks, projectiles, loose bricks, bots, damage,
  sounds, and text on the screen.
- [Change the terrain](terrain.md): find, dig, paint, and flatten the ground of a running world.
- [Add a terrain biome](biomes.md): terrain scripts, and how to ship them in a mod.
- [Use other mods](dependencies.md): depend on a mod and use its gates, content, and Luau
  functions, with recipes to paste.
- [Share code between mods](sharing-code.md): how mods require each other's modules, and
  how to write a library.

## Tools and reference

- [The game's API docs](api-docs.md): where the game keeps its Luau type definitions and HTML
  reference, and how to point an editor at them.
- [Console commands](commands.md): create, pack, unpack, and hot reload mods.
- [Test mods](testing.md): type checks, hot reloads, and test scripts.
- [Use the remote console](remote-console.md): send commands and Luau to your running game from a terminal.
