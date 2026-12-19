# Things to know

Behavior found while building the mods in this repo, which the API docs don't spell out.

## Luau

- `integer` is a type of its own, separate from `number`: literals like `5i`, and
  `integer.tonumber(v)` to convert. Integer fields and ports accept plain numbers.
  Mixing the two in arithmetic is an error.
- `assert(v, msg)` returns all its arguments. Wrap it in parentheses, `(assert(v))`, before
  passing it on.
- `_G` is read-only, and `require` stays inside your mod.
- `math.random` is shared by every mod: another mod's `math.randomseed` resets yours. Don't
  use it where predictable output matters.
- `os.time()` gives whole seconds; `os.clock()` is precise but has no fixed starting point.
  `os.date` is not available.

## Components and wires

- A component's handler runs on every pulse to an exec input. A component marked `pure` runs
  once when placed and again whenever a wired input changes.
- The handler also runs with every exec input low: once when the component is placed (not
  when its world loads), and whenever a script outside the handler writes one of its output
  fields, even with the value it already has. Writes to its inputs, and writes from inside its own
  handler, don't run it. So an exec gate's handler should return unless its Exec input is
  set, and a pure gate whose outputs a deferred task writes runs again (lib_helpers' gate
  runner does both checks).
- An Array Var or Map Var can't be written from inside a component's handler (the game refuses
  "structural changes" there). Write it from `task.defer`, then pulse your exec output on the
  next tick so later gates see the new values.
- `Array Var Ref` and `Map Var Ref` wires connect to `Component` fields. Lua reads the
  variable's `.value`: a list, or a key-to-value table.
- `.value` is a **copy**: `map.value[k] = v` changes nothing. Assign a whole table. Every read
  and write copies the whole variable, so its cost grows with its size.
- A Map Var holds at most 65,535 entries. A string value, like a string field written from
  Lua, keeps its first 32,768 bytes.
- A Map Var or Array Var has one value type: assigning a list retypes it to the type of its
  first element, and mixed values are converted.
- A Lua error inside a handler is logged with its file and line. Writes made before the error
  stay, and the component keeps working.

## Mods

- Mods must sit directly in `Saved/Mods`; subfolders aren't searched
  ([The folder name](layout.md#the-folder-name)).
- A dependency `type` or `order` the game doesn't know drops the whole mod without a warning,
  and `"optional": true` does nothing ([Dependencies](layout.md#dependencies)).
- A define-stage error while loading a world leaves the world with base content only: no mod
  loads, not only the broken one ([log lines](commands.md#log-lines-to-look-for)).
- `br.Content.Reload` re-runs only the files that changed. A module you didn't touch keeps
  its state but loses its tasks, so start tasks from a module you reload, or restart them.
  A mod that other loaded mods depend on is the exception: its reload runs all of its
  modules and all of theirs again, and every one starts over
  ([Share code between mods](sharing-code.md#hot-reload)).
- A table you require from another mod is frozen, and so is the library's own copy: neither
  side can write to it ([Share code between mods](sharing-code.md#required-tables-are-frozen)).
- A mod's `assets/` folder holds prefabs only. Other files there are ignored without a warning.
