# Share code between mods

A mod can `require` the modules of another mod that it lists in `dependencies`, in both
stages. A library mod puts its API in a module, and the mods that depend on it require that
module. Nobody copies source files.

## How the game runs mod scripts

- All mods' **server scripts share one Luau VM**. Each file gets its own environment, so a
  global you assign stays in that file. `_G` and the string metatable are read-only.
- All mods' **define scripts** (`define.luau`, `updates.luau`, `final.luau`) share a second
  VM. It is a separate VM from the server one, so nothing passes from the define stage to the
  server stage.
- A module runs once per VM, and every `require` of it gets the value it returned.
- Mods run in dependency order. A mod listed under `dependencies` with `"order": "After"` (the
  default) runs first, in every stage, and its hook handlers run before yours.

Because the VM is shared, a module you require from another mod refers to the same table its own
code uses. Calls into it cost the same as calls inside your own mod.

## Require another mod

Use `@<mod_id>/path/to/file` without `.luau`:

```luau
local Text = require("@my_lib/server/text")
local Tuning = require("@my_lib/shared/tuning")
```

- The other mod must be in your `bundle.json` `dependencies`, as `Required` or as an
  `Optional` one that the world loads. Otherwise `require` raises an error that names the
  mod, such as `require: package 'my_lib' is not active`.
- Both stages can require any of its modules. Each VM runs its own copy of a module, so a
  module required from both stages, such as one under `shared/`, doesn't share state between
  them.
- `@<your_mod_id>/...` works inside your own mod as a path from its folder.
- A module that hasn't run yet runs when you first require it, as part of the mod that owns
  it: its tasks and hooks belong to that mod, and in the define stage its definitions use that
  mod's ID.

## Types from another file

`require` gives your editor the types of everything in the table that the file returns:

```luau
local Text = require("@my_lib/server/api")
Text.shout("hi") -- known to take a string and return a string
```

To name a type of your own in another file, declare it with `export type`. Use it through the
name you gave the required file:

```luau
-- my_lib/server/shapes.luau
--!strict
export type Box = { width: number, height: number }

local Shapes = {}

function Shapes.area(box: Box): number
    return box.width * box.height
end

return Shapes
```

```luau
-- my_lib/server/server.luau
--!strict
local Shapes = require("./shapes")

local door: Shapes.Box = { width = 4, height = 8 }
print(Shapes.area(door)) --> 32
```

- For a file in another mod, the editor needs a `.luaurc` that says where that mod is. See
  [Require another mod](luau-setup.md#require-another-mod).
- A file that only passes another one on, such as `return require("./shapes")`, passes on its
  functions but not its named types. Export each type again:

  ```luau
  --!strict
  local Shapes = require("./shapes")
  export type Box = Shapes.Box
  return Shapes
  ```

- `pcall(require, ...)` gives no types. [Optional dependencies](#optional-dependencies) shows
  how to add them.
- Types are only for your editor. The game doesn't check them while the mod runs.

## Required tables are frozen

The game freezes a table that one mod requires from another, with every table inside it
(metatables included, unless they are protected). A write to it raises
`attempt to modify a readonly table`. That freezes the table itself, not a copy, so the
library can't change it any more either:

- Don't put state that changes in the table you export, or in a table it holds. Keep it in
  locals of the module (`local count = 0`) or in tables the export doesn't reach, and give
  other mods functions that read it (`Lib.count()`).
- Settings that other mods want to change go in per-call options
  (`Lib.run(text, { maxSteps = 1000 })`), not in a shared table.
- A table you have to keep writable but still hand out can go out as a read-only view, such
  as Luau Helpers' `Helpers.freeze(t)`: the view is frozen already and its metatable is
  protected, so the game leaves `t` alone and your code keeps writing to it.
- Requiring one of a library's internal modules freezes that module for the library as well.
  Require only the module a library documents as its API.

## Wrap another mod's functions

You can't assign to a required table, so to change what another mod's function does, use
`Wrap(target, name, make)` in a server script. `target` is the table you required, `name` is
a key of it that holds a function, and `make` gets the previous function and returns the new
one:

```luau
local Text = require("@my_lib/server/api")

Wrap(Text, "shout", function(parent)
    return function(s: string): string
        return parent(s) .. "!!"
    end
end)
```

A library's API works the same way. This makes every `json.encode` call indent its output:

```luau
local Json = require("@json/server/api")

Wrap(Json, "encode", function(parent)
    return function(value, opts)
        opts = table.clone(opts or {})
        opts.indent = opts.indent or 2
        return parent(value, opts)
    end
end)
```

- A wrap changes calls made through the table: `Json.encode(v)` from any mod runs it. Code
  inside the library that calls its own functions directly doesn't.
- Layers from several mods stack in load order, then in the order each mod calls `Wrap`.
- `Wrap` works only in server scripts, and not inside a Guard, Intercept, Execute or Migrate
  handler. Call it at startup in `server.luau`: when the library reloads, the game runs your
  mod again and your wraps are made again.
- Call sibling functions through the module table (`Text.shout(s)`), not through a local
  copy, so wraps from other mods apply.
- `Wrap` raises an error such as `Wrap: 'encode' does not exist on target table` when `name`
  isn't a real key of the table, for example a name the table only serves through an
  `__index` metamethod. A library should export every function as a real key (see
  [Recommended pattern for a library mod](#recommended-pattern-for-a-library-mod)).

## A library and a mod that uses it

`my_lib/server/text.luau` is an ordinary module:

```luau
--!strict
local Text = {}

function Text.shout(s: string): string
    return string.upper(s) .. "!"
end

return Text
```

`my_lib/server/api.luau` is the one module other mods require:

```luau
--!strict
-- The Lua API other mods require as "@my_lib/server/api".
return require("./text")
```

`my_lib/server/server.luau` loads it at startup, so it runs as part of `my_lib`:

```luau
--!strict
require("./api")
```

The `bundle.json` of `my_mod`, which uses it, depends on the library:

```json
"dependencies": [
    { "modId": "base", "version": ">=0.4.0" },
    { "modId": "my_lib", "version": ">=1.0.0", "type": "Required", "order": "After" }
]
```

`my_mod/server/server.luau`:

```luau
--!strict
local Text = require("@my_lib/server/api")
print(Text.shout("hello")) --> HELLO!
```

The define stage works the same way. `my_lib/define/shapes.luau` returns a table, and
`my_mod/define/define.luau` requires it:

```luau
--!strict
local Shapes = require("@my_lib/define/shapes")
print("area", Shapes.area(3, 4)) --> area	12
```

## Optional dependencies

When a dependency is `Optional` and the world doesn't load that mod, `require` raises an
error. Catch it with `pcall`:

```luau
local ok, Text = pcall(require, "@my_lib/server/api")
if not ok then
    Text = nil
end
```

Your editor doesn't know the types of what `pcall` returns. To get them, take the type from a
plain `require`. It is only read by the editor, so it doesn't fail when the mod isn't there:

```luau
type TextApi = typeof(require("@my_lib/server/api"))

local ok, found = pcall(require, "@my_lib/server/api")
local Text: TextApi? = if ok then found else nil

if Text then
    print(Text.shout("hello"))
end
```

## Hot reload

`br.Content.Reload` reloads the mods whose files changed ("Reloaded 2 script package(s) in
place.").

- **A mod that others depend on:** it runs all of its modules again, and so does every
  loaded mod that depends on it. Their state starts over, and the dependents require the new
  tables. Their tasks and hooks are replaced too, so a mod that starts a task or
  registers a callback at startup does it again by itself.
- **A mod that no loaded mod depends on:** a changed module is updated in place (code that
  holds its table sees the new functions), unchanged modules keep their state, and
  `server.luau` runs again. Tasks end with the reload, so start them from `server.luau`.
- A table kept from before a reload (in the console, say) still works, with the old code.

## Try things in the console

You can call a mod's functions from the console while the game runs, with `br.Lua.Execute`,
`br.Lua.ExecuteScript` (files in `Saved/Luau/`), or `eval` in the [remote console](remote-console.md).
They share their globals, so what you set in one command is there in the next. They can't see a mod's globals, but they can require the API of
any mod the world loads, such as `require("@my_lib/server/api")`, which freezes it as it does
for a mod.

## Recommended pattern for a library mod

- Keep the code in ordinary modules, and export one API module, `server/api.luau`, that
  returns the table other mods use. Define-stage helpers go in a module under `define/` (or
  `shared/`, when both stages use them).
- Load the API module from `server.luau`, so its tasks belong to the library from the start.
- Keep state out of the exported tables: the game freezes them.
- Export every function as a real key of the API table, not through an `__index`
  metamethod, so that other mods can `Wrap` it. If the API has to look a function up each
  time it runs, so that code holding the table reaches a module that a hot reload updated in
  place, export a small function under each name that does the lookup:

  ```luau
  local Text = require("./text")
  local Api = {}
  for name, v in Text do
      if type(v) == "function" then
          Api[name] = function(...)
              return Text[name](...)
          end
      end
  end
  return Api
  ```

  Its values are functions, not tables, so the game's freeze of `Api` doesn't reach `Text`.
- Document the `modId`, the require path and the API in a "Use it from your mod" section.
- Tell people who use the library to depend on it with `"type": "Required", "order": "After"`, and
  to require it at the top of their scripts. If their mod also works without the
  library, they should use `pcall` and handle `nil`.
- Library mods that only offer gates or components need none of this: other mods use them
  through `Content.Component.Get("my_lib:...")` and wires.
