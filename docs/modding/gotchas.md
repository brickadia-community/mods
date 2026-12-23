# Things to know

Behavior that the API docs don't spell out.

## Luau

- `integer` is a type of its own, separate from `number`: literals like `5i`, and
  `integer.tonumber(v)` to convert. Integer fields and ports accept plain numbers.
  Mixing the two in arithmetic is an error.
- `assert(v, msg)` returns all its arguments. Wrap it in parentheses, `(assert(v))`, before
  passing it on.
- `_G` is read-only, and `require` only reaches your own mod and the mods in its `dependencies`.
- `math.random` is shared by every mod: another mod's `math.randomseed` resets yours. Don't
  use it where predictable output matters.
- `os.time()` gives whole seconds; `os.clock()` is precise but has no fixed starting point.
  `os.date` is not available.
- With `--!nonstrict`, the type check doesn't notice a misspelled member. `--!strict` does. These come up
  often: a `Vector3` has `:Len()`, `:Dist(other)`, and `:Normalized()`, but no `:Length()` or `.Unit`.
  `q:Rotate(v)` turns a vector, and `q * v` doesn't. A player has a `displayName` and no `name`.
- `Quat.FromAxisAngle` takes radians.

## Hooks, tasks, and objects

- Don't place logic gates or add components in top-level code. Wait for `Game.Loaded`
  ([The server stage](stages.md#the-server-stage)).
- A hook has `Observe`, `Intercept`, and `Guard`, and `Where` to filter. There is no `Connect`.
- An `Intercept` handler can change or cancel what happens, but can't add or remove things, not even
  disconnect a hook. That fails with `makes a structural change`. Put such work in `task.defer`.
- Reading anything but `alive` from an object that is gone raises `UObject has been destroyed`. Players,
  bots, and grids can go between two ticks, so check `alive` after every wait.
- `task.every(seconds, fn)` returns a thread. Stop it with `task.cancel(thread)`. An error in `fn` doesn't
  stop it: the same error then fills the log many times a second. lib_helpers'
  [`Helpers.ticker`](../mods/lib_helpers/api.md#helperstickerfn-options-ticker) logs it once.
- Game methods need a colon: `player:Message(text)`. Reading `player.Message` raises
  `unknown property 'Message'`.
- `announce(text)` shows color tags as plain text. For colored chat, call `player:Message(text)` for each
  player, or lib_helpers'
  [`Helpers.messageAll(text)`](../mods/lib_helpers/api.md#helpersmessagealltext).
- A player's name can hold `<`, `>`, or `_`, which change how a colored line looks. Escape it first with
  [`Helpers.escapeMarkup`](../mods/lib_helpers/api.md#helpersescapemarkups-string).
- Some things only happen near players: the [ground of a terrain world](terrain.md#find-the-ground) isn't
  solid anywhere else.

## Definitions

One mistake in a define script keeps the whole mod from loading. The log line names the definition and
the field. The usual ones:

- `is the same value as ...; give each its own`: one table is used in two places, such as a list of
  colors for a weapon and its pickup. Use `table.clone`, also for the tables inside it.
- `It has no direct damage type`: each projectile needs a `directDamageType`, even with no damage.
- `unknown unit`: a game rule field has a `unit` that the game doesn't know. Leave it out, and put the
  unit in the name or the tooltip.
- `Package 'my_mod' has no file 'assets/...'`: a prefab was renamed or didn't get copied.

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
- A mod's `assets/` folder holds prefabs and [terrain scripts](biomes.md#ship-terrain-in-a-mod). Other
  files there are ignored without a warning.
- A world has its own copy of a mod's game mode, and it can have one of its terrain scripts. Changes to
  those don't show up in worlds that you already have ([What a world keeps of its own](worlds.md#what-a-world-keeps-of-its-own)).
