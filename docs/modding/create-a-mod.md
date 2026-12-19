# Create a mod

Create a new mod from the "+ New Mod" button in the mods list, or run this in the game/server console:

```text
br.Content.New my_mod
```

It creates `Saved/Mods/my_mod` with three files (see [Console commands](commands.md)):

- `bundle.json`, which names the mod and lists what it depends on. The folder name is the
  mod's `modId`, and the mod already depends on `base`, the game's own package.
- `define/define.luau`, the [define stage](stages.md), with `--!strict` and a commented-out
  example that copies the pistol.
- `server/server.luau`, the [server stage](stages.md), with `--!strict` and no code yet.

Then:

1. In `bundle.json`, set `name` to the name players see and `description` to a sentence about
   the mod. Leave the other fields (`id`, `authors`, `tags`, `color`, the timestamps) as the
   game wrote them.
2. In `define/define.luau`, delete the commented-out example and keep the `--!strict` line.

Every id the mod defines starts with its `modId`, such as `my_mod:array_average`. See
[Mod layout](layout.md) for the folders a mod can have.
