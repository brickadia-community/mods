# Worlds and mods

A world lists the mods it needs as dependencies in its own `bundle.json`, in the same form as
a mod's (see [Dependencies](layout.md#dependencies)):

```json
{ "modId": "my_mod_id", "version": ">=1.0.0", "type": "Required", "order": "After" }
```

- Loading the world loads those mods and the mods they require, in dependency order, and no
  others. A mod in `Saved/Mods` that neither the world nor a loaded mod needs doesn't run.
- If a mod is missing, the load fails with `World requires missing mod(s): ...`. If its
  `bundle.json` version is outside the range, it fails with
  `World requires incompatible mod version(s): ...`.
- Mods' bricks and gates save with the world, fields included, and load back with their wires.

A world's terrain comes from its own terrain scripts, not from its mods: see
[Add a terrain biome](biomes.md).
