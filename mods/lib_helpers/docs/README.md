# Luau Helpers

Share code: `82r-12p-86a`.
View [In-Game](steam://run/2199420//?galleryMod=82r-12p-86a) or in the [Gallery](https://brickadia.com/gallery/82r-12p-86a).

General-purpose Luau helpers for any mod, so each mod doesn't keep its own copy.

For every mod:

- one time pool per tick for every mod built on it (6 ms by default). Time one mod leaves
  unused goes to the others, and mods that had to wait go first. A call that runs past its
  mod's limit is paid back on the next ticks, so each mod averages at most its limit;
- a time limit per mod with a queue, and per-tick counters;
- owners: who placed a component, and restricted owners (offline, or without the Bypass
  Applicator Limits permission) for lower limits on servers that enforce building limits;
- memory quotas per owner;
- stats of the time each mod and each owner used over the last 60 ticks;
- a task, every tick or every so many seconds, that starts again after a content reload ends
  it and doesn't fill the log when it fails;
- a list of hooks to disconnect together;
- colored chat for every player, with player names that can't change how it looks;
- safe text for string fields: the 32,768-byte limit as one constant, a cleaner that
  replaces bytes a field refuses, and a check that also catches the encoded surrogates
  `utf8.len` lets through;
- text helpers: cutting at a character boundary, quoted snippets for messages, a
  linear-time trim, and percent-encoding with a character class of your choice;
- hex and base64 (standard and URL-safe, strict or loose), the codecs lib_crypto uses;
- caches capped by count and by bytes, plain or LRU with constant-time eviction;
- component maps that drop the entries of deleted components by themselves, and `alive`
  and `typeName` reads that never raise;
- input coercion with one meaning per helper, and number checks that take the game's
  integer type;
- optional dependencies, values kept across a reload of your mod, telling a stack overflow
  from other errors, key counts, and picking limits for restricted owners;
- read-only views of API tables;
- a logger that folds repeated messages.

For mods that add logic gates:

- a gate definer that turns a table of gate specs into components and gate bricks, with
  the house ports (Exec, Exec Out, Failed) and localization keys;
- a gate runner that calls your Lua for each gate, writes only the outputs that changed,
  puts the reason for a failure in Error, sets Failed, and fires Exec Out once per run;
- deferred Array Var and Map Var writes, numbered per run so a stale run never lands after
  a newer one, and read-only Var ports that a failed run leaves alone;
- deferred runs for work that takes several ticks: Exec Out fires when it ends, a newer
  pulse replaces it, and an optional Busy output shows it working;
- fairness between owners: gates waiting for time queue per owner, and the owner whose
  gates used the least time lately goes next, so one player's thousands of gates, or slow
  ones, can't hold back another's;
- caps per owner on waiting gates and on runs that work over several ticks, which fail
  only that owner's gates.

For test scripts, [`server/test`](testing.md) has a rig that places, wires, and pulses
logic gates, stand-ins for gate fields and Vars, checks (deep equality, value text, a pass
and fail counter, and a seeded random generator), and Jest-style `describe`, `it`, and
`expect`. [`Helpers.test`](api.md#tests) runs a mod's tests from chat, with a `$` line.

regex, lib_id, lib_canvas, json, lib_pack, lib_datetime, lib_bignum, sql, and lib_crypto
are built on it. The mod has no gates of its own.

## Use it from your mod

Add it to your `bundle.json` dependencies. `Required` makes the game load it with your mod,
even when a world lists only your mod, and `"order": "After"` runs it first:

```json
{ "modId": "lib_helpers", "version": ">=0.4.0", "type": "Required", "order": "After" }
```

Then require its API, once, at the top of `server/server.luau` (see
[Share code between mods](https://mods.brickadia.dev/modding/sharing-code.html)):

```luau
local Helpers = require("@lib_helpers/server/api")
print(Helpers.int("12.9"), Helpers.str(nil) == "", Helpers.FIELD_BYTES) --> 12	true	32768
Helpers.logger()("ready") --> [my_mod] ready (the game puts your mod id on every line)
```

Your other modules can require it the same way. The game freezes the table, so it can be
read and called but not changed.

In the define stage, require the gate definer:

```luau
local Gates = require("@lib_helpers/define/gates")
```

When lib_helpers isn't installed, a world that uses your mod doesn't load, and the game
says `World requires missing mod(s): lib_helpers. Pass -AllowMissingMods to force load
without them.`

## Write a gate with lib_helpers

A gate mod keeps its gates as plain data in `define/gate_specs.luau`, read by both stages.
This one counts the words of a text and writes them into an Array Var.

`my_words/define/gate_specs.luau`:

```luau
--!strict
local Spec = require("@lib_helpers/define/spec")
local In, Out = Spec.In, Spec.Out

return {
    {
        id = "count_words", name = "Count Words", icon = "list-check", exec = true,
        summary = "Counts the words in Text and writes each one into the Words array.",
        tags = "words count split text list",
        ports = {
            In.str("Text", "", "The text to split at spaces."),
            In.array("Words", "An Array Var Ref filled with each word."),
            Out.int("Count", 0, "How many words Text has."),
            Out.str("Error", "", "Why the run failed, or empty."),
        },
    },
}
```

`my_words/define/define.luau`:

```luau
--!strict
local Gates = require("@lib_helpers/define/gates")

Gates.define("my_words", require("./gate_specs"), { category = "Text - Words" })
```

`my_words/server/gates.luau`:

```luau
local Helpers = require("@lib_helpers/server/api")

local kit
kit = Helpers.gates({
    mod = "my_words",
    specs = require("../define/gate_specs"),
    run = {
        count_words = function(c)
            local text = Helpers.str(c.Text)
            if #text > 4096 then
                return false, "Text is longer than 4,096 bytes"
            end
            local words = {}
            for word in string.gmatch(text, "%S+") do
                table.insert(words, word)
            end
            local list = kit:var(c, "Words")
            return { Count = #words }, if list then { { list, words } } else nil
        end,
    },
})
kit:start()
```

`my_words/server/server.luau`:

```luau
require("./gates")
```

The game shows a **Count Words** gate in the *Text - Words* category with the ports Exec,
Text, Words, Count, Error, Exec Out, and Failed. A pulse on Exec with `Text` set to
`ExamplePlayer joined the game` and an Array Var wired into Words gives Count 4, fills the
array with the four words on the next tick, and then fires Exec Out once. 4,097 bytes of
text give Count 0, the reason in Error, Failed true, and Exec Out still fires once.

## How gates behave

- **Exec gates run only on a pulse to Exec.** The game also calls a gate's Execute handler
  with Exec low: once when the gate is placed, and whenever a script outside the handler
  writes one of the gate's output fields (even the same value). The runner ignores those
  calls.
- **Pure gates** (no `exec`) run when an input changed since their last run.
- **Exec Out fires once per run**, failed or not. **Failed** is a boolean output: true when
  the run failed, false when it worked. **Error**, when the gate has it, is the reason as
  text, empty after a run that worked.
- A run that fails writes each output's default, unless the runner was made with
  `keepOutputs`. An output without a default (a `component` output) keeps its value.
- String outputs are written as a string field takes them: null characters and bytes that
  aren't UTF-8 become U+FFFD, and text past 32,768 bytes is cut at a character boundary.
- A call that raises a fault (an error with a position, such as indexing `nil`) logs it,
  with repeats folded, as well as failing the run.
- A run that returns Var writes makes them on the next tick, with its other outputs and
  Exec Out, because the game refuses structural changes inside a handler. A run that fails
  empties the wired variables on the next tick, except those of array and map ports with
  `readOnly = true`, which the gate only reads, and those the mod's `keepVar` keeps. When
  the gate runs again before the next tick, only the newest run's step happens.
- A [deferred run](api.md#deferred-runs) fires Exec Out when its work ends. A pulse while it
  works replaces it, a removed gate drops it quietly, and a script reload fails it with
  `The run was stopped by a script reload`. A `Busy` output is true while it works.
- With a time budget, gates past it wait for the next tick, each owner's in a queue of its
  own. The owner whose gates used the least time over the last few ticks goes next, so an
  owner whose gates take long can't hold back one whose gates are quick. An exec gate
  pulsed again while it waits still runs once, with its inputs as they are then, and fires
  Exec Out once. All PUBLIC bricks count as one owner. A script reload that makes the
  runner again drops the gates waiting then, without Exec Out.
- The time a gate takes counts the runner's own work for it too: writing its outputs, its
  Var writes on the next tick, and a failure.
- An owner may have 512 exec gates and 10,000 pure gates of one mod waiting, and 16
  deferred runs of one mod working (the mod can set its own caps for each). Past that,
  that owner's gates fail with
  `This owner has too many <name> gates waiting for time` (or `working at once`), with
  the mod's name for players (the runner's `name` option); other
  owners' gates go on. A pure gate that failed this way runs again when one of its inputs
  changes.

## Limits

The gates of all mods built on lib_helpers together use at most 6 ms of each tick by default.

Lower limits for restricted owners are built in but off by default, so every owner gets the
higher limits; hosts turn them on with the [Luau Helpers Limits](#change-the-limits) rule.
When they are on, an owner is **restricted** unless the owner is PUBLIC or is
online with the Bypass Applicator Limits permission; an owner who is offline is restricted.
Mods use it for limits the game's own `restrictedMax` can't express, such as the length of a
text input: lib_bignum takes numbers of at most 2,000 digits (100 with a Modulus), JSON Query
at most 20,000 steps, the cron gates at most 256 bytes per input, and a Canvas Display in
Bricks mode at most 64 by 64 from restricted owners. Their memory is capped too:

| Whose gates | Memory, across all mods |
|---|---|
| One restricted owner | 32 MB |
| PUBLIC bricks | 32 MB |
| All restricted owners and PUBLIC together | 512 MB |

PUBLIC isn't restricted. Its bricks come from scripts and from players allowed to paste
without ownership, and they all share one owner, so while the limits are on its gates share
one memory quota, and a mod may count all PUBLIC bricks as one restricted owner for caps of
its own, as sql's caps on SQL Table and SQL Database gates do.

## Change the limits

Hosts set these limits for the whole server with the **Luau Helpers Limits** game rule. In
Edit Game, add it to the game mode and change its fields. Without the rule, the defaults
apply. A change takes effect within half a second.

| Field | Default | What it does |
|---|---|---|
| Gate Time Per Tick | 6 ms | Time of each tick the gates of all mods built on lib_helpers may use together. Each mod also has a limit of its own. |
| Limit Restricted Owners | off | Turns on the lower limits and the memory limits for restricted owners. |
| Memory Per Owner | 32 MB | Memory the gates of one restricted owner may hold, across all mods. |
| Memory For PUBLIC | 32 MB | Memory the gates of PUBLIC bricks may hold together, across all mods. |
| Memory For Everyone | 512 MB | Memory the gates of all restricted owners and PUBLIC may hold together. |

The memory limits apply only while Limit Restricted Owners is on.

To see where the time goes, run this in the server console (Luau):

```luau
return require("@lib_helpers/server/api").printStats()
```

It prints the time per tick each mod and each owner used over the last 60 ticks, how many
gates wait, and the longest tick. The tick lengths are wall time, so they count work the
mods' time doesn't, such as the server's own.

The [Lua API](api.md) lists every function and option.

## Credits

The mod is under the MIT License, like the rest of the repo.

- The icon and screenshot draw the [Luau](https://luau.org) logo
  ([logo.svg](https://github.com/luau-lang/site/blob/master/logo.svg)). Luau is under the MIT
  License, and its README encourages the logo for attribution.
- The `describe`, `it`, and `expect` of `server/test.luau` copy the API style of
  [Jest](https://jestjs.io) (MIT): the matcher names and what `toBeCloseTo` accepts. The
  `.never` in place of Jest's `.not` is how [Jest Lua](https://github.com/jsdotlua/jest-lua)
  (MIT) spells it, since `not` is a Luau keyword.
- `Test.random` steps the example `rand` of the C standard (multiplier 1103515245,
  increment 12345), and `Test.seeded` the 32-bit generator of *Numerical Recipes*
  (multiplier 1664525, increment 1013904223), seeded through Knuth's multiplicative hash
  (2654435761). Hex and base64 follow RFC 4648, and percent-encoding RFC 3986.
- Test data:
  - Base64 test vectors from [RFC 4648](https://www.rfc-editor.org/rfc/rfc4648)
    (IETF Trust).
