# Use other mods

Your mod can build on another mod: use its bricks and gates, change its content, or call its
Lua functions. You never copy its files. You list it as a dependency in `bundle.json`, and the
game loads it before yours. Then you can `require` the other mod's modules, and call its
functions as if they were your own.

Each recipe below is complete: paste it, change the names, and it works. The examples use a
library called `my_lib`; swap in the real `modId`.

## 1. Add the dependency

Every recipe starts here. In your `bundle.json`, add the other mod to `dependencies`:

```json
{
    "type": "Mod",
    "modId": "my_mod",
    "name": "My Mod",
    "version": "1.0.0",
    "description": "What my mod does.",
    "dependencies": [
        { "modId": "base", "version": ">=0.4.0" },
        { "modId": "my_lib", "version": ">=1.0.0" }
    ]
}
```

That entry is `Required` and loads `my_lib` first, which are the defaults. With it, `my_lib`
loads whenever your mod does, even if the world doesn't list it. If `my_lib` isn't installed, a
world that needs your mod fails with
`World requires missing mod(s): my_lib. Pass -AllowMissingMods to force load without them.`

## 2. Use its bricks and gates

Players can place another mod's bricks and gates in any world that loads that mod, and the
dependency from step 1 makes sure it loads. No code is needed.

To make your own variant, derive from its content in your define script:

```luau
--!strict
-- define/define.luau
local base = Content.Component.Get("my_lib:counter")
if base then
    Content.Component.Derive("my_lib:counter", "my_mod:big_counter", {
        displayName = NSLOCTEXT("my_mod", "big_counter", "Big Counter"),
    })
end
```

## 3. Change its content

Edit another mod's definitions in `define/updates.luau`. It runs after every mod's
`define.luau`, so the other mod's content exists by then:

```luau
--!strict
-- define/updates.luau
local counter = Content.Component.Get("my_lib:counter")
if counter then
    counter.displayName = NSLOCTEXT("my_mod", "counter", "Tally")
end
```

## 4. Call its Lua functions

Require the module the other mod documents as its API. The path starts with `@` and the
other mod's `modId`:

```luau
--!strict
-- server/server.luau
local MyLib = require("@my_lib/server/api")

Player.Joined:Observe(function(event)
    announce(MyLib.shout(event.player.displayName .. " joined"))
end)
```

Require it once, at the top of the file, and keep it. The same works in your define scripts
for the modules a library offers to the define stage, such as `require("@my_lib/define/gates")`.
If your editor says `Unknown require`, see [Require another mod](luau-setup.md#require-another-mod).
The table you get is the library's own, so calls into it cost the same as calls inside your
mod. The game freezes it: you can read it and call its functions, but a write to it raises
`attempt to modify a readonly table`. To change what one of its functions does, see `Wrap` in
[Share code between mods](sharing-code.md#wrap-another-mods-functions).

Each library in this repo has a "Use it from your mod" section on its page, with its require
path and real calls.

## 5. Optional Dependencies

To work with or without the other mod, mark the dependency `Optional`:

```json
{ "modId": "my_lib", "version": ">=1.0.0", "type": "Optional", "order": "After" }
```

An `Optional` mod loads only when the world or another mod needs it. When it isn't loaded,
`require` raises an error, so require it through `pcall` and check for `nil`:

```luau
local ok, MyLib = pcall(require, "@my_lib/server/api")
if not ok then
    MyLib = nil
end

local function shout(text: string): string
    if MyLib then
        return MyLib.shout(text)
    end
    return string.upper(text)
end
```

## 6. Conflicting Dependencies

If your mod conflicts with another one, block it:

```json
{ "modId": "old_mod", "version": ">=1.0.0", "type": "Blocked", "order": "None" }
```

A world that needs both fails with
`my_mod is incompatible with old_mod >=1.0.0, and old_mod 1.0.0 is active.`

## Rules for the dependency entry

- Spell `type` and `order` exactly as shown: `Required`, `Optional` or `Blocked`, and `After`,
  `Before` or `None`. Any other value drops your whole mod without a warning.
- `require` works only for a mod in your `dependencies`: any other raises an error.
- Leave `order` as `After` (the default) when you call the other mod's functions, so it runs
  first and its hook handlers run before yours.
- A hot reload of the library runs your mod again too, and your scripts require the new
  tables. See [Share code between mods](sharing-code.md#hot-reload).

The full field list is in [Mod layout](layout.md#dependencies). To write a library that other
mods can call, see [Share code between mods](sharing-code.md).
