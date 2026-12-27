# Lua API

Two parts, one per stage:

- the [gate definer](#gate-definer), in the define stage, from
  `require("@lib_helpers/define/gates")`;
- everything else, in the server stage, from `require("@lib_helpers/server/api")` (see
  [Use it from your mod](README.md#use-it-from-your-mod)). Below, `Helpers` is that table.

In the examples, `kit` is a gate runner that `Helpers.gates` made.

## Index

| Name | |
|---|---|
| **[Gates](#gates)** | |
| [Gate specs](#gate-specs) | The plain-data table both stages read for each gate. |
| [`Gates.define`](#gatesdefinemodid-specs-options) | Defines a component and a gate brick per spec (define stage). |
| [`Gates.brick`](#gatesbrickbrickid-brick) | Defines one gate brick, with body ports only for the ports a gate always uses (define stage). |
| [`Helpers.gates`](#helpersgatesoptions-kit) | Makes the runner that calls your Lua for each gate. |
| [`kit:later`](#kitlaterc-onstop-run) | A run that finishes later, from a task. |
| **[Fields](#fields)** | |
| [`Helpers.FIELD_BYTES`](#helpersfield_bytes) | The bytes a string field keeps. |
| [`Helpers.set`](#helperssetc-name-value-boolean) | Writes a field only when its value changed. |
| [`Helpers.fieldText`](#helpersfieldtexts-string) | Text as a string field can hold it. |
| [`Helpers.isFieldText`](#helpersisfieldtexts-boolean) | Whether a string field takes the text as it is. |
| [`Helpers.int`, `finite`, `str`, `text`, `xy`, `plain`](#coercion) | Read any field value as one type, never failing. |
| [`Helpers.isFinite`](#helpersisfinitev-boolean) | Whether a value is a finite number. |
| [`Helpers.whole`](#helperswholev-lo-hi-number) | A whole number in a range, or `nil`. |
| [`Helpers.alive`](#helpersalivec-boolean) | Whether a component still exists. |
| [`Helpers.typeName`](#helperstypenamec-string) | A component's type name, or `nil`. |
| **[Text](#text)** | |
| [`Helpers.isUtf8`](#helpersisutf8s-boolean) | Whether text is valid UTF-8 without encoded surrogates. |
| [`Helpers.cut`](#helperscuts-n-suffix-string) | Cuts text at a character boundary. |
| [`Helpers.snippet`](#helperssnippets-n-string) | Quoted, cut text for a message. |
| [`Helpers.trim`](#helperstrims-string) | Trims white space in linear time. |
| [`Helpers.percentEncode`](#helperspercentencodes-set-string), [`percentDecode`](#helperspercentdecodes-strict-string) | `%XX` encoding with a character class of your choice. |
| [`Helpers.escapeMarkup`](#helpersescapemarkups-string) | Text, such as a player's name, that shows as it is in chat. |
| **[Hex and base64](#hex-and-base64)** | |
| [`Helpers.hex`, `unhex`](#helpershexdata-string-and-helpersunhextext-string) | Lowercase hex and back. |
| [`Helpers.base64`](#helpersbase64data-options-string), [`unbase64`](#helpersunbase64text-options-string--buffer--nil) | Standard and URL-safe base64, strict or loose. |
| **[Collections](#collections)** | |
| [`Helpers.cache`](#helperscacheoptions-cache) | A cache capped by count and by bytes. |
| [`Helpers.componentMap`](#helperscomponentmapoptions-map) | A map that drops the entries of deleted components. |
| [`Helpers.count`](#helperscountt-number) | How many keys a table has. |
| [`Helpers.freeze`](#helpersfreezet-table) | A read-only view of an API table. |
| **[Time](#time)** | |
| [`Helpers.frame`](#helpersframe-number) | A tick count. |
| [`Helpers.ticker`](#helperstickerfn-options-ticker) | A task, every tick or every so many seconds, that starts again after a reload. |
| [`Helpers.share`](#helperssharename-options-share) | A share of the time pool every mod draws on. |
| [`Helpers.perTick`](#helpersperticklimit-counter) | Counts calls per key per tick. |
| [`Helpers.stats`](#helpersstats-table), [`printStats`](#helpersprintstatsprint-string) | The time each mod and owner used lately. |
| **[Owners and limits](#owners-and-limits)** | |
| [`Helpers.ownerOf`](#helpersownerofc-number) | The owner of a component's brick. |
| [`Helpers.restricted`](#helpersrestrictedx-options-boolean) | Whether an owner gets the lower limits. |
| [`Helpers.limitFor`](#helperslimitforx-normal-restricted-options-any) | Picks the limits for an owner. |
| [`Helpers.setting`](#helperssettingname-any) | One of lib_helpers' limits. |
| [`Helpers.rule`](#helpersruleid-fields-function) | Reads a game rule's values, set in Edit Game. |
| [`Helpers.quota`](#helpersquotamod-quota) | Memory charged to each gate's owner. |
| **[Other helpers](#other-helpers)** | |
| [`Helpers.keep`](#helperskeepkey-make-any) | A value that survives a reload of your mod. |
| [`Helpers.hooks`](#helpershooks-hooks) | A list of hooks to disconnect together. |
| [`Helpers.messageAll`](#helpersmessagealltext) | Sends colored chat to every player. |
| [`Helpers.optional`](#helpersoptionalok-api-any) | The API of an optional dependency, or `nil`. |
| [`Helpers.isStackOverflow`](#helpersisstackoverflowerr-boolean) | Whether an error is a stack overflow. |
| [`Helpers.logger`](#helpersloggerprefix-options-message---) | A print that folds repeated messages. |
| **[Tests](#tests)** | |
| [`Helpers.addTests`](#helpersaddtestsmodid-load-options) | Registers a mod's in-game tests. |
| [`Helpers.test`](#helperstestmodid-options-string), [`testAll`](#helperstestallextra-options-string) | Runs them. |

## Handles

A runner, a share, a ticker, a counter from `perTick`, a component map, a list of hooks, and
a quota are handles. The game's freezing of what your mod exports leaves them working, so your
API may hand them out. A handle shows only the methods and fields this page lists for it: any
other name reads as `nil`, and every write raises `<key> is read-only`, so a holder can't read
or change the object behind it. A cache is a table of functions that keep their state in
locals, which is safe to hand out too.

## Gates

### Gate specs

Both stages read the same plain-data gate specs, so a mod keeps them in one file
(`define/gate_specs.luau`) that `define/define.luau` and `server/gates.luau` both require.

A gate is a table:

| Key | | |
|---|---|---|
| `id` | string | The component is `<modId>:<id>`, its gate brick `<modId>:<id>_gate`. |
| `name` | string | Display name. |
| `icon` | string | A glyph of `base:brick_icons`, such as `check`. |
| `summary`, `tags` | string | Description and search tags. |
| `ports` | list | The gate's ports, without Exec, Exec Out, and Failed. |
| `exec` | boolean? | Whether it is an exec gate. Without it, the definer's `exec` option decides. Gates that aren't exec gates are `pure`. |
| `failed` | boolean? | `false` leaves the Failed output off an exec gate. |
| `category` | string? | Category name; without it, the definer's `category` option. |
| `componentList` | boolean? | Whether the gate's component is in the component list, so players can add it to other bricks. Without it, the definer's `componentList` option decides. |

Each port is a call from `define/spec`, which names its direction and kind:

```luau
local Spec = require("@lib_helpers/define/spec")
local In, Out = Spec.In, Spec.Out

ports = {
    In.str("Text", "", "The text to split at spaces."),
    In.int("Limit", 10, "The most words to count.", { min = 0 }),
    In.array("Words", "An Array Var Ref filled with each word."),
    Out.int("Count", 0, "How many words Text has."),
    Out.str("Error", "", "Why the run failed, or empty."),
},
```

| Call | Field type |
|---|---|
| `In.str`, `Out.str` | text |
| `In.int`, `Out.int` | integer |
| `In.num`, `Out.num` | number |
| `In.bool`, `Out.bool` | boolean |
| `In.vector`, `Out.vector` | Vector3 |
| `In.color`, `Out.color` | linear Color |
| `In.justification` | the game's Left, Center, or Right |
| `In.component`, `Out.component` | a component wire |
| `In.array`, `In.map` | an Array Var Ref or Map Var Ref wire |
| `Setting.str`, `.int`, `.num`, `.bool` | a details-panel setting with no wire |

- Value ports take `(name, default, tooltip?, options?)`. Component, array, and map ports have
  no default: `(name, tooltip?, options?)`.
- `default`: the field's default; for an output, also the value a failed run writes.
  Outputs are never saved.
- The label on the port is the name with a space between words (`MiterLimit` shows as
  "Miter Limit", `Param1` as "Param 1"). Set another in options: `{ label = "Name" }`.
- `readOnly = true` in options marks an array or map input whose variable the gate only
  reads: a failed run leaves it as it was, where it empties the variables of other array
  and map ports.
- `optional = true` in options marks a port a gate doesn't always need, such as limits,
  names, and tuning. When a gate has optional ports, its brick gets a port on its body only
  for the others, and players wire the optional ones from the gate's own wire menu. Put
  the port players use most first: the ports on the body follow the order of the list.
- Any other options are field settings copied onto the field, such as `{ min = 0, max = 3 }`.

An output named `Error` gets the reason for a failure as text, in a form a text field
takes: null characters and bytes that aren't UTF-8 become U+FFFD, and it is cut to 32,768
bytes. When even that can't be written, Error says `The run failed, and its reason
couldn't be written to Error`. A boolean output named `Busy` is true while a
[deferred run](#deferred-runs) works, and false once it ends.

### Gate definer

```luau
local Gates = require("@lib_helpers/define/gates")
```

#### `Gates.define(modId, specs, options?)`

Defines one component and one gate brick per spec. Exec gates get an `Exec` input first and
`Exec Out` and `Failed` outputs last; the component icon is `Component_Gate`. The components
are made for their gate bricks, so they stay out of the component list unless a spec or the
`componentList` option says otherwise.

| Option | | |
|---|---|---|
| `category` | string? | Category of gates whose spec has none. |
| `exec` | boolean? | Whether gates without an `exec` key are exec gates. |
| `leading` | list? | Field tables (already localized) put right after `Exec` on every exec gate, such as a shared `Canvas` input. |
| `componentList` | boolean? | Whether gates without a `componentList` key show their component in the component list (default `false`). |

Localization keys are in your mod's namespace: the gate id, `<id>_summary`, `<id>_tags`,
`<id>_<port in lowercase>` and that key with `_tip`, `gate_exec`, `gate_exec_out`,
`gate_failed`, `gate_failed_tip`, and `category_<name in lowercase, non-letters as _>`.

Call it from `define.luau` or `updates.luau`.

#### `Gates.brick(brickId, brick)`

Defines one gate brick, for a mod that defines its gate components itself.
`Gates.define` makes its gate bricks with it.

| Field | | |
|---|---|---|
| `components` | list | The brick's components, the gate's own first. |
| `fields` | list | The fields of the gate's component, as `Content.Component.Define` takes them. |
| `optional` | table | The names of the fields with no port on the brick's body, as keys set to `true`. |
| `icon` | string | The icon on the brick, such as `"base:brick_icons/bolt"`. |
| `displayName`, `category`, `searchTags` | | The gate component's own, already localized. |

With no optional ports, the game builds the brick with a port for every field with a wire.
With optional ports, the brick is the game's gate brick for the other ports (exec ports
first, then the rest in field order, inputs on one side and outputs on the other), and the
optional ports are wired from the gate's menu. The game has gate bricks for up to 4 exec
and 8 other ports a side, but not for every count: a gate whose other ports have no gate
brick keeps a port on its body for every field.

### Gate runner

#### `Helpers.gates(options): kit`

Makes a runner for one mod's gates. `kit:start()` hooks each gate's Execute handler.

| Option | | |
|---|---|---|
| `mod` | string | Your mod id. |
| `name` | string? | The mod's name for players, in the default messages below (default `mod`), such as `"JSON"`. |
| `specs` | list | The gate specs. |
| `run` | table | Gate id to its call, `function(c)`, where `c` is the gate's component. |
| `exec` | boolean? | As in the definer. |
| `before` | function? | Runs before every call, inside its error handling. |
| `message` | function? | Turns an error value into the Error text. The default takes a table's `message` string, or `tostring` of anything else. |
| `keepOutputs` | boolean? | A failed run leaves the outputs as they were instead of writing their defaults. |
| `keepVar` | function? | `keepVar(v)`: true for a wired variable that a failed run leaves as it is instead of emptying it, such as one that holds data of its own. Var writes the call returns still go to it. |
| `tickSeconds` | number or function? | Call time all the mod's gates may use per tick, in seconds, as their share of the [shared pool](#shared-time). Past it, or when the pool is empty, gates wait for the next tick, each owner's in turn. Without it every gate runs at once; their time still counts in the pool. |
| `maxWaiting` | number? | With `tickSeconds`: most exec gates waiting at once (default 10,000). More fail with `busyMessage`. Pure gates don't count here. |
| `busyMessage` | string? | Default `Too many <name> gates are waiting for time this tick`. |
| `maxOwnerWaiting` | number or function? | With `tickSeconds`: most exec gates of one owner waiting at once (default the `ownerWaiting` setting, 512). More of that owner's fail with `ownerBusyMessage`. A function is called with no arguments and gives the number. |
| `maxOwnerPureWaiting` | number or function? | With `tickSeconds`: most pure gates of one owner waiting at once (default the `ownerPureWaiting` setting, 10,000). More of that owner's fail with `ownerBusyMessage`, and each runs again when one of its inputs changes. A function is called with no arguments and gives the number. |
| `ownerBusyMessage` | string? | Default `This owner has too many <name> gates waiting for time`. |
| `maxOwnerRunning` | number or function? | Most [deferred runs](#deferred-runs) of one owner working at once (default the `ownerRunning` setting, 16). A function gets the owner's index and gives the number. |
| `ownerRunningMessage` | string? | Default `This owner has too many <name> gates working at once`. |
| `weight` | number? | The mod's part of the pool when it is hungry, relative to the other mods (default 1). |
| `share` | share? | The [share](#shared-time) to draw on, instead of the one named after `mod`. |

A call returns one of:

- a table of outputs by field name (outputs it leaves out get their default), or `nil` for
  none;
- the same, and a list of variable writes `{ { variable, value }, ... }`, made on the next
  tick, with the outputs and Exec Out after them (anything else there fails the run);
- `false` and a reason: the run failed;
- a run from [`kit:later(c)`](#deferred-runs): the run ends when your work calls
  `run:finish`;

or raises an error: the run failed with that error.

After each run the runner writes the outputs that changed, then Failed when it changed,
then fires Exec Out (see [How gates behave](README.md#how-gates-behave)). String outputs
go through [`fieldText`](#helpersfieldtexts-string) first. An output that a run leaves out
and whose spec has no default (a `component` output, say) keeps its value, after a failed
run too. An error while writing an output also makes the run fail. The time of those
writes, of the Var writes on the next tick, and of a failure counts in the runner's share
with the call, charged to the gate's owner.

A call that raises an error with a position (`<module>:<line>: ...`, what a fault such as
indexing `nil` gives) also logs it, with repeats folded. Raise reasons on purpose as a
table with a `message`, with `error(reason, 0)`, or return `false, reason`: those aren't
logged.

A runner is a [handle](#handles) with the methods below and the field `share`.

#### `kit:start()`

Hooks every gate's Execute handler and, with `tickSeconds`, starts the tick task. Call it
when your gate script runs (`server/server.luau`, or a module it requires such as
`server/gates.luau`). A second call while the runner is started does nothing. It also ends
the [deferred runs](#deferred-runs) that a runner made earlier for the same mod and gates
left behind (see the reload rule there).

#### `kit:stop()`

Unhooks the gates and ends the tick task. Gates waiting for time stay queued until
`kit:start()` hooks them again.

#### `kit:var(c, port): variable?`

The Array Var or Map Var wired into an `array` or `map` port of the gate being run, or
`nil` when nothing is wired. Raises `<Port Display Name> must be wired to an Array Var Ref`
(or `a Map Var Ref`) when the wire comes from the other kind, and `no Var Ref port <port>`
when the gate has no such port. Only for use inside a call: anywhere else it raises
`Kit:var is only for gate calls`.

#### `kit:runGate(c, id)`

Runs gate `id` on component `c` at once, outside the budget and the Exec check. For tests.

#### `kit:queued(): number`, `kit:queuedBy(owner): number`

How many gates wait for time: all of them, or one owner's.

#### `kit.share`

The runner's [share](#shared-time) of the pool, named after `mod`. Work of the mod that
runs outside the runner can draw on it too.

#### Gates that wait

With `tickSeconds`, a gate whose owner has nothing waiting runs at once while the share has
time, unless an owner that waits used less time lately. Otherwise it waits: each owner's
gates queue in the order they came, and while there is time the owner whose gates used the
least time lately goes next (the time each owner used halves every tick). Its gates run
until it used more than the owner after it, so a quick owner's gates aren't held back one
per tick behind a slow owner's. An exec gate pulsed again while it waits keeps its place
and runs once, with its inputs as they are when it runs, and fires Exec Out once. A pure
gate waits once and keeps its old outputs until it runs.

All PUBLIC bricks are one owner (0) in the turns, so their gates share one turn and one set
of caps. A gate call that a run inside the tick task sets off (an output write can) waits
for its turn in the same tick. A script reload that makes the runner again drops the gates
waiting then: they don't run, and an exec gate among them fires no Exec Out.

### Deferred runs

A gate whose work takes several ticks returns a run from its call and finishes it later,
from a task. The work reads its inputs and variables in the call, then goes on in the
task. There it waits for time with `run:wait()` and does its work in slices with
`run:slice(fn)`, so the work counts in the runner's share, charged to the gate's owner,
like a call.

```luau
local kit
kit = Helpers.gates({
    mod = "my_mod",
    specs = require("../define/gate_specs"),
    run = {
        slow_sum = function(c)
            local list = kit:var(c, "Numbers")
            if not list then
                return false, "Numbers isn't wired to an Array Var"
            end
            local numbers = table.clone(list.value)
            local thread
            local run = kit:later(c, function()
                task.cancel(thread)
            end)
            thread = task.spawn(function()
                local sum, i = 0, 1
                while i <= #numbers do
                    if not run:wait() then
                        return -- replaced, or the gate is gone
                    end
                    run:slice(function()
                        local stop = math.min(i + 999, #numbers)
                        for k = i, stop do
                            sum += numbers[k]
                        end
                        i = stop + 1
                    end)
                end
                run:finish({ Sum = sum })
            end)
            return run
        end,
    },
})
kit:start()
```

#### `kit:later(c, onStop?): run`

Makes a run of the gate being called, `c`. Only for use inside a call, once per call, and
the call must return it. `onStop()` runs when the run is replaced (see below): cancel its
task there. When `c`'s owner already has `maxOwnerRunning` runs of this runner working, it
raises `ownerRunningMessage` instead, which fails the run.

#### `kit:canLater(c): boolean`

Whether a call on `c` may make a run with `kit:later`. Check it before starting work that a
refused run would waste. At the limit, it first ends the runs of gates that were removed
(see `kit:dropGone`).

#### `kit:dropGone(): boolean`

Ends the runs of this runner whose gate was removed, calling their `onStop`, so that they
no longer count toward `maxOwnerRunning` or a limit of your own on waiting runs. A run finds
out on its own only when asked whether it is active, which a long queue may take a while to
do. It does the work at most once a tick and returns whether it did. Each call looks at up
to 256 runs, going on from where the last one stopped, so a long list takes a few ticks.
Its time counts toward the runner's share, as part of the gate's run when a call makes it.

#### `run:finish(values?, writes?)`

Ends the run with what a call returns: a table of outputs and an optional list of variable
writes, or `false` and a reason. The runner writes them as it does for a call: outputs
that changed, Error, Failed, and then Exec Out once; writes, with the outputs and Exec Out
after them, on the next tick. Called inside the call (the work ended at once), the gate
gets the result as if the call had returned it. Once the run is no longer active it does
nothing.

#### `run:wait(): boolean`

From the run's task: waits, a tick at a time, until the runner's share has time, then
returns whether the run is still active. A wait that finds no time makes the share hungry,
so it goes first on the next tick.

#### `run:slice(fn, ...): ...`

Runs `fn(...)`, bills the time it took to the gate's owner in the runner's share, and
returns what `fn` returned. When `fn` raises, the time is billed and the error raised again.
Keep one slice short (about 1 ms): a slice is never cut short.

#### `run:fail(err)`

`run:finish(false, err)`: ends the run as failed with an error value or a reason.

#### `run:active(): boolean`

Whether the work should go on. It turns false when a newer run of the gate starts, when a
script reload replaces the runner, or when the gate is removed.

#### `kit:running(): number`

How many runs made by `kit:later` are still working. Use it to refuse new work past a
limit (`return false, "Too many gates are running at once"`).

#### How a deferred run behaves

- **Busy**: a gate with a boolean `Busy` output gets `true` when its call returns a run
  that hasn't finished, and `false` when the run ends, worked or failed. A run finished
  inside its call never sets it.
- **A new run replaces the old one.** A pulse while a run works (or, for a pure gate, a
  changed input) calls the old run's `onStop`; the old run never writes its outputs or
  fires Exec Out, and only the new one does.
- **A removed gate** makes `run:active()` false; `run:finish` does nothing, without an
  error.
- **A script reload** (`br.Content.Reload`) ends the tasks of the runs still working. When
  the mod's gate script makes its runner again and calls `kit:start()`, each of those runs
  fails on the next tick with Error `The run was stopped by a script reload`, Failed true,
  Busy false, and Exec Out once. A runner made again for the same mod id also makes the old
  runner's runs inactive (a mod may have several runners with different gates; each keeps
  its own runs). A reload of lib_helpers itself runs every mod built on it again and
  starts its own state over, so the runs working then end with it.
- `kit:var` works only inside the call: read the variables there and keep what the work
  needs.

## Fields

### `Helpers.FIELD_BYTES`

`32768`: a Lua write to a string field keeps only this many bytes.

### `Helpers.set(c, name, value): boolean`

Writes field `name` only when its value changed, comparing integer fields as numbers.
Returns whether it wrote.

### `Helpers.fieldText(s): string`

`s` as a string field can hold it: null characters and bytes that aren't UTF-8 become
U+FFFD, and the text is cut to `FIELD_BYTES` at a character boundary. A write of text that
isn't UTF-8 to a string field fails, so pass text that echoes user input (an error message
that quotes it, say) through this first. The gate runner does it for **Error** and for every
string output.

```luau
print(Helpers.fieldText("ok"))                           --> ok
print(#Helpers.fieldText("ok" .. string.char(255)))      --> 5 (U+FFFD is 3 bytes)
```

### `Helpers.isFieldText(s): boolean`

Whether a string field takes `s` as it is: a string with no null character, valid UTF-8, and
no encoded surrogate. The length isn't checked: a longer text is cut, not refused. Use it to
fail with a reason of your own; `fieldText` instead mends the text.

```luau
if not Helpers.isFieldText(name) then
    return nil, "Name must be UTF-8 text without null characters"
end
```

### Coercion

Each takes any field value and never fails. For text, `str` turns any value into a string
(`str(4)` is `"4"`), `text` keeps only a string (`text(4)` is `""`), and
[`fieldText`](#helpersfieldtexts-string) makes a string safe to write to a field.

| Function | Gives |
|---|---|
| `Helpers.int(v): number` | A whole number: integers and numbers rounded down, numeric strings parsed. NaN, infinities, and anything else give 0. |
| `Helpers.finite(v): number` | A finite number, fraction kept: integers converted; NaN, infinities, strings, and anything else give 0. |
| `Helpers.str(v): string` | `""` for `nil`, `tostring(v)` for anything else. |
| `Helpers.text(v): string` | `v` when it is a string, else `""`. |
| `Helpers.xy(v): (number, number)` | The X and Y of a Vector3, each through `finite`; `0, 0` for anything else. |
| `Helpers.plain(v): any` | An integer as a number; anything else as it is. |

### `Helpers.isFinite(v): boolean`

Whether `v` is a finite number: an integer, or a number that is neither NaN nor an
infinity. A number field only takes a finite number, so check a result before writing it.

```luau
local mean = sum / count
c.Mean = if Helpers.isFinite(mean) then mean else 0
```

### `Helpers.whole(v, lo?, hi?): number?`

`v` as a plain number when it is a whole number from `lo` to `hi` (each optional and
inclusive): an integer, or a finite number with no fraction. Anything else, numeric strings
included, gives `nil`. Unlike `int`, it doesn't round, so use it to check an argument rather
than to read a field.

```luau
local function repeatText(text, times)
    local n = Helpers.whole(times, 0, 1000)
    if not n then
        error("times must be a whole number from 0 to 1,000", 2)
    end
    return string.rep(text, n)
end
print(repeatText("ab", 3), repeatText("ab", 2i)) --> ababab	abab
```

### `Helpers.alive(c): boolean`

Whether `c` is a component (or brick) that still exists. `nil`, plain values, and anything
whose `alive` can't be read give `false`, so it never raises.

### `Helpers.typeName(c): string?`

The type name of component `c`, such as `"MapVar"` or `"my_mod:my_gate"`, or `nil` when it
can't be read. A deleted component tests false in `if c then`, so check what you were given
with this instead.

```luau
local target = c.Target -- a Component input
if Helpers.typeName(target) ~= "MapVar" then
    return false, "Target must be a Map Var"
end
```

## Text

The game's string fields refuse a null character and text that isn't UTF-8. `utf8.len`
lets the encoded surrogates U+D800 to U+DFFF through (bytes `ED A0` to `ED BF`), which the
fields refuse too; these helpers check for them. [`isFieldText`](#helpersisfieldtexts-boolean)
and [`fieldText`](#helpersfieldtexts-string) are under [Fields](#fields).

### `Helpers.isUtf8(s): boolean`

Whether `s` is valid UTF-8 with no encoded surrogate. Null characters are allowed, so this
is the check for text that goes on to a Lua table or a variable rather than a field.

### `Helpers.cut(s, n, suffix?): string`

`s` cut to at most `n` bytes, the suffix included, without splitting a character. Text of
`n` bytes or fewer comes back as it is, without the suffix. `string.sub` cuts in the middle
of a character, and a field then refuses the text.

```luau
print(Helpers.cut("naïve café", 8, "..."))   --> naïv...
print(Helpers.cut("short", 8, "..."))        --> short
```

### `Helpers.snippet(s, n?): string`

`s` quoted for a message (`string.format`'s `%q`) and cut to `n` bytes (default 40) with
`...`, so an error can show what it was given without echoing a whole 32 KB input.

```luau
error("Not a color: " .. Helpers.snippet(text), 0) --> Not a color: "#12345z"
```

### `Helpers.trim(s): string`

`s` without the white space (what `%s` matches) at either end, in time linear in its length.
The usual `string.match(s, "^%s*(.-)%s*$")` takes time quadratic in a long run of spaces
inside the text, which a player can type.

### `Helpers.percentEncode(s, set): string`

`s` with each byte that the pattern class `set` matches written as `%XX` (upper case hex).
Put `%%` in the set so that `%` itself is encoded. The bytes are looked up in a table, so
this is much quicker than `string.gsub` with a function.

```luau
-- a URI component, as JavaScript's encodeURIComponent writes it
print(Helpers.percentEncode("a b&c/é", "[^%w%-_%.~!*'()]")) --> a%20b%26c%2F%C3%A9
-- text that can sit between commas in a line of your own format
print(Helpers.percentEncode("x,y%z", "[%%,%c]"))           --> x%2Cy%25z
```

### `Helpers.percentDecode(s, strict?): string?`

`s` with each `%XX` (either case) read back as its byte. Other text, including a `%` not
followed by two hex digits, stays as it is; with `strict` such a `%` gives `nil` instead.

```luau
print(Helpers.percentDecode("x%2Cy%25z"))  --> x,y%z
print(Helpers.percentDecode("100%", true)) --> nil
```

### `Helpers.escapeMarkup(s): string`

`s` with `<`, `>`, and `_` written as `&lt;`, `&gt;`, and `&und;`, so that chat or a text
display shows them instead of reading them as markup. Use it on text a player wrote, such as a
name, before you put it between tags of your own. To shorten the text too, cut it first: a cut
could split an `&lt;`. Escaping text twice does no harm.

```luau
print(Helpers.escapeMarkup("<b>Example_Player</>")) --> &lt;b&gt;Example&und;Player&lt;/&gt;
```

`announce` already shows tags as plain text, so give it the text as it is.

## Hex and base64

Hex and base64 text as RFC 4648 defines them. Each takes a string or a buffer. Encoders
return strings; decoders return strings, or `nil` for malformed text. lib_crypto's
`Crypto.hex` and `Crypto.base64` are these same functions.

### `Helpers.hex(data): string` and `Helpers.unhex(text): string?`

Lowercase hex, two digits per byte, and back. `unhex` takes either case and gives `nil` for
an odd length or any other character.

```luau
print(Helpers.hex("hi"), Helpers.unhex("6869"), Helpers.unhex("68 69")) --> 6869	hi	nil
```

### `Helpers.base64(data, options?): string`

Standard base64 (`+` and `/`) with `=` padding, or with `{ url = true }` URL-safe base64
(`-` and `_`) without padding, which suits ids and tokens in text fields and chat.

### `Helpers.unbase64(text, options?): string | buffer | nil`

The bytes base64 text spells. By default decoding is strict, so each byte string has exactly
one accepted text: the padding must match (standard text is padded, `url` text isn't) and
the unused low bits of the last character must be zero.

| Option | | |
|---|---|---|
| `url` | boolean? | The URL-safe alphabet, without padding. |
| `loose` | boolean? | The text ends at its first `=` (what follows is ignored), padding isn't needed and the unused bits may hold anything. A character outside the alphabet, or a length that leaves one character over, still gives `nil`. This is how jq and most command-line tools read base64. |
| `buffer` | boolean? | Gives the bytes as a buffer, without a copy into a string. |

```luau
print(Helpers.base64("hi"), Helpers.base64("hi", { url = true }))  --> aGk=	aGk
print(Helpers.unbase64("aGk"))                                     --> nil (no padding)
print(Helpers.unbase64("aGk", { loose = true }))                   --> hi
```

## Collections

### `Helpers.cache(options): cache`

A cache capped by its number of entries and by the sizes of its entries added up. When an
entry wouldn't fit, a plain cache starts over empty, which costs nothing on a hit; an LRU
cache drops its least recently used entries until the new one fits, each in constant time.
An entry bigger than the whole cap isn't kept, so one huge input can't push out the rest.

| Option | | |
|---|---|---|
| `count` | number | The most entries. |
| `bytes` | number? | The most the entries' sizes may add up to (default no limit). |
| `lru` | boolean? | Drop the least recently used entries instead of starting over. |

| Method | |
|---|---|
| `cache:get(key): any` | The value kept for `key`, or `nil`. In an LRU cache it becomes the most recently used. |
| `cache:set(key, value, size?): boolean` | Keeps `value` for `key` (`nil` drops it). `size` is what the entry counts toward `bytes`, a number of at least 0: by default the length of a string key, else 0. Any other size raises an error. Returns `false` when the entry is bigger than `bytes` and isn't kept. |
| `cache:delete(key)` | Drops the entry for `key`. |
| `cache:clear()` | Drops every entry. |
| `cache:count(): number` | How many entries it holds. |
| `cache:bytes(): number` | Their sizes added up. |

```luau
-- parsed recipes by their text: at most 256, and 64 KB of text in all
local parsed = Helpers.cache({ count = 256, bytes = 65536, lru = true })

local function parse(text)
    local hit = parsed:get(text)
    if hit then
        return hit
    end
    local recipe = parseRecipe(text) -- your own parser
    parsed:set(text, recipe)
    return recipe
end
```

### `Helpers.componentMap(options?): map`

A table keyed by component that drops the entries of deleted components by itself. The
game's Luau has no ephemerons: in a weak-keyed table, an entry whose value refers to its
key (a state that remembers its component, say) never goes. A component map holds its
entries strongly and sweeps them instead: after about as many new entries as it held at its
last sweep, it drops those whose component is gone, so a sweep costs a constant amount per
entry made. Keys that aren't game objects (Lua tables, say) are never dropped by a sweep.

| Option | | |
|---|---|---|
| `onDrop` | function? | Called as `onDrop(component, value)` for each entry a sweep drops. If it raises an error, the other entries still get their call, then the first error is raised. |
| `sweepAfter` | number? | New entries before the first sweep, and the fewest between two (default 64). |

| Method | |
|---|---|
| `map:get(c): any` | The value kept for `c`, or `nil`. |
| `map:set(c, value)` | Keeps `value` for `c`; `nil` drops the entry. |
| `map:take(c): any` | Drops the entry for `c` and returns its value. |
| `map:sweep(): number` | Sweeps now and returns how many entries are left. |
| `map:count(): number` | How many entries it holds. |
| `map:clear()` | Drops every entry. |

Iterate it with `for c, value in map do`. A map is a [handle](#handles).

```luau
local states = Helpers.componentMap({ onDrop = function(c, st)
    task.cancel(st.task)
end })

local function stateOf(c)
    local st = states:get(c)
    if not st then
        st = { component = c, task = task.every(1, function() --[[ ... ]] end) }
        states:set(c, st)
    end
    return st
end
```

### `Helpers.count(t): number`

How many keys table `t` has, which `#` doesn't tell for a map.

```luau
print(Helpers.count({ a = 1, b = 2, [10] = 3 })) --> 3
```

### `Helpers.freeze(t): table`

A read-only view of `t`: reads, `#`, and iteration go through to `t`, and to read-only views
of the tables inside it; every write raises `<key> is read-only`. `t` itself stays as it
was, so the mod that owns it can still change it, and the view shows the change. Frozen
tables and values that aren't tables come back as they are.

Read a view with `for k, v in view`, `#`, and indexing. To `pairs`, `ipairs`, and `next` it
looks empty, `table.concat`, `table.find`, and `table.unpack` see nothing in it, and
`table.clone` raises `protected metatable`. Copy it with a `for` loop when you need a plain
table.

The game freezes a table another mod requires from yours, and every table inside it, in
place: after that your own code can't change them either. When your API has to hand out a
table that your mod keeps changing, export a view of it instead. The view is frozen already
and its metatable is protected, so the game leaves `t` alone. Keep the limits a gate uses in
a table of your own that the API doesn't hand out, and let callers pass theirs per call
(`Lib.run(text, { maxSteps = 1000 })`).

## Time

### `Helpers.frame(): number`

A tick count that goes up by one every tick.

### `Helpers.ticker(fn, options?): ticker`

A task that calls `fn()` every tick, or every `every` seconds. A content reload that
leaves the module holding it unchanged keeps the module's state but ends its tasks, so
call `ticker:ensure()` from your hook handlers to start it again.

| Option | | |
|---|---|---|
| `every` | number? | Seconds from one call to the next (default 0: every tick). |
| `stale` | number? | Seconds a call may be late before `ensure` starts the task again (default 0.25). |
| `frame` | function? | A tick count, such as `Helpers.frame`. With it, the task is stale only once its call is also more than two ticks of that count late, so one long tick isn't taken for an ended task. |
| `onStart` | function? | Runs each time the task starts. |
| `onError` | function? | Gets the error when `fn` fails (default: logs it, repeats folded); the task goes on. |

`ticker:start()` starts (or restarts) it, `ticker:ensure()` restarts it when stale, and
`ticker:stop()` ends it. `ticker:isStale()` says whether its next call is more than `stale`
seconds late (and, with `frame`, more than two ticks). A ticker is a [handle](#handles) with
those four methods.

An error in `fn` is logged once and then only counted for a while, where one in a
`task.every` fills the log. A loop that needs nothing more is one line:

```luau
Helpers.ticker(updateScores, { every = 0.5 }):start()
```

A pure gate's Execute handler can't start a task, so `ensure` there starts it on the next
tick instead and returns true. It returns false only when even that is refused; it then
tries again after another `stale` seconds. The gate runner calls `ensure` from every gate
call, so its tick task comes back by itself after a reload; only where `ensure` returns
false do pure gates run at once, outside the time budget.

### Shared time

All mods built on lib_helpers draw on one pool of time per tick, the Time Per Tick of
[lib_helpers' limits](README.md#limits) (6 ms). A runner with `tickSeconds` takes a
share of it by itself. Work that runs outside a runner (a task that works in slices, a
poll) takes a share with `Helpers.share` and asks it for time.

### `Helpers.share(name, options?): share`

The share named `name`: your mod id, or `<modId>:<part>` for a second one with a limit of
its own. The same name gives the same share; options given again replace the ones they
name. A share is a [handle](#handles) with the five methods below.

| Option | | |
|---|---|---|
| `seconds` | number or function? | The share's own limit per tick. Without it only the pool limits it. |
| `weight` | number? | Its part of the pool when hungry, relative to other hungry shares (default 1). |
| `floor` | number? | Seconds it may use per tick even when the pool is empty, once it found no time on the tick before (default 0.0005), so each mod that waits gets at least one call per tick. Not while it carries over that much or more from earlier ticks. |
| `waiting` | function? | Returns how many items wait for time, for the stats. |

On the tick after a share found no time, its reservation is held back from the other shares
for the whole tick, even while it asks for nothing, until it calls `share:release()`.

#### `share:left(): number`

Seconds the share may use now: at most its own limit less what it used, and at most what
the pool has left. 0 means wait for the next tick. Ask only when there is work to do: a 0
makes the share **hungry**, and on the next tick the pool is reserved for the hungry shares
first, split by weight; the others take what is left.

What a share used counts this tick and carries over: each tick takes its pace off it, the
share's limit or the pool's seconds, whichever is less, and the pool's own use carries over
the same way. A call that took 7 ms against a 4 ms limit leaves 3 ms for the next tick, so
the share's calls average at most its limit. At most four paces are carried, so a call that
took 500 ms holds the share back for about four ticks, not a hundred; the stats keep the
500 ms.

#### `share:spend(seconds, owner?)`

Counts the seconds the work used, against the share, the pool and, for the stats, the
owner (see [Owners and limits](#owners-and-limits)). Time past the share's limit carries
over to the next ticks.

#### `share:release()`

Says the share is done for this tick: what it didn't use of its reservation goes to the
other shares.

#### `share:measure(owner?, fn, ...): ...`

Runs `fn(...)`, spends the time it took, charged to `owner` when given, and returns what it
returned. `share:measure(fn, ...)` leaves the owner out. When `fn` raises, the time is spent
and the error raised again.

#### `share:hungry(): boolean`

Whether the share found no time on the tick before, so it goes first on this one.

```luau
local share = Helpers.share("my_mod:sweep", { seconds = 0.002 })
local queue = {}

Helpers.ticker(function()
    while #queue > 0 do
        local seconds = share:left()
        if seconds <= 0 then
            return -- the rest waits; the share goes first next tick
        end
        local item = table.remove(queue, 1)
        share:measure(Helpers.ownerOf(item.gate), item.work)
    end
    share:release()
end):start()
```

A call is never cut short, so keep one call short (about 2 ms at most, in steps or slices):
the later ticks pay back an overrun, but the tick it happens in runs that much longer.

### `Helpers.perTick(limit): counter`

Counts calls per key per tick. `counter:take(key)` counts one and returns whether it is
within `limit`, and whether it is the first call past it this tick (to report the overrun
once). Keys are held weakly; `nil` is a key too. A counter is a [handle](#handles) with
that one method.

```luau
local counter = Helpers.perTick(2000)
local within, first = counter:take(display)
if not within then
    if first then
        log("more than 2000 calls in one tick")
    end
    return false, "over budget"
end
```

### `Helpers.stats(): table`

The time used over the last 60 ticks:

| Field | |
|---|---|
| `ticks` | The ticks it covers, 60. |
| `budget` | The pool's seconds per tick. |
| `seconds` | Seconds used in those ticks. |
| `perTick` | Seconds used per tick on average. |
| `longestTick`, `averageTick` | Tick lengths in seconds. |
| `mods` | By share name: `seconds`, `perTick`, `limit`, `waiting`, `hungry`. |
| `owners` | By owner index: `seconds`, `perTick`, `name`. |

`seconds` and `perTick` count only the time spent through shares: gate runs and the work
mods spend into their shares. A tick's length is the wall time from its start to the start
of the next one, so it counts everything that ran in it, inside lib_helpers or not: a long
tick that the shares don't explain was spent elsewhere, such as in a handler's own work
before its gate ran. A script reload's pause can show as one long tick.

### `Helpers.printStats(print?): string`

Prints the stats, one line per share and per owner, busiest first, and returns the text.

## Owners and limits

### `Helpers.ownerOf(c): number`

The owner of component `c`'s brick: its index in the world's owner table, 0 for PUBLIC, or
-1 when it can't be read (a component without a brick). Bricks loaded from a prefab keep
their saved owners.

### `Helpers.restricted(x, options?): boolean`

Whether an owner is restricted: `enforceLimits` is on, and the owner is offline or online
without the `bypassPermission`. `x` is a component, for its brick's owner, or an owner index,
such as one `Helpers.ownerOf` gave earlier. The answer is kept for 5 seconds.

PUBLIC (0) isn't restricted unless `options.countPublic` is true. Scripts and players
allowed to paste without ownership all share that one owner, so a cap per owner, such as
sql's caps on SQL Table and SQL Database gates or the memory quotas, counts PUBLIC as one
restricted owner while limits apply. Without limits nothing is restricted, PUBLIC included.

| Option | | |
|---|---|---|
| `countPublic` | boolean? | Count PUBLIC as restricted while `enforceLimits` is on (default `false`). |

Use it for limits the game's `restrictedMin` and `restrictedMax` can't express, such as the
length of a text input:

```luau
if #filter > 4096 and Helpers.restricted(c) then
    return false, "Filter is at most 4,096 bytes for owners without the Bypass Applicator Limits permission"
end
```

The game itself clamps a number field's `restrictedMax` on wires only while the gamemode
enforces building limits, for owners other than PUBLIC; Lua writes are never clamped, and
prefab pastes always are.

### `Helpers.limitFor(x, normal, restricted, options?): any`

`restricted` when `x`'s owner is restricted, else `normal`: the limits for one run. `x` and
`options` are as in `Helpers.restricted`.

```luau
local LIMITS = { maxSteps = 100000 }
local RESTRICTED_LIMITS = { maxSteps = 20000 }

local function run(c)
    local limits = Helpers.limitFor(c, LIMITS, RESTRICTED_LIMITS)
    return evaluate(c.Expression, limits) -- your own work, within those limits
end

-- at most 64 gates for each restricted owner, PUBLIC counted as one
local cap = Helpers.limitFor(owner, 256, 64, { countPublic = true })
```

### `Helpers.restrictedId(owner): boolean`

Deprecated: use `Helpers.restricted(owner)`, which takes an owner index too. Whether the
owner is restricted, with PUBLIC never restricted.

### `Helpers.limitsEnforced(): boolean`

Deprecated: use `Helpers.restricted(x, { countPublic = true })` or `Helpers.limitFor` with
that option for the rule it was for. Whether the per-owner limits apply (`enforceLimits`).

### `Helpers.setting(name): any`

The value of one of [lib_helpers' limits](README.md#limits), in the units the code works in.
The first five follow the [Luau Helpers Limits](README.md#change-the-limits) rule while a
host has added it; the table gives their defaults.

| Setting | Value | Rule field |
|---|---|---|
| `serverSeconds` | `0.006` | Gate Time Per Tick |
| `enforceLimits` | `false` | Limit Restricted Owners |
| `ownerBytes` | 33,554,432 (32 MB) | Memory Per Owner |
| `publicBytes` | 33,554,432 (32 MB) | Memory For PUBLIC |
| `serverBytes` | 536,870,912 (512 MB) | Memory For Everyone |
| `bypassPermission` | `BR.Permission.BuildLimitBypass.Applicator` | |
| `ownerWaiting` | `512` | |
| `ownerPureWaiting` | `10000` | |
| `ownerRunning` | `16` | |

Any other name gives `nil`. A mod can use it to follow a setting with a cap of its own, such
as the runner's `maxOwnerRunning` as a function.

```luau
print(Helpers.setting("ownerWaiting")) --> 512
```

### `Helpers.rule(id, fields): function`

Reads a game rule: a set of values a host adds to the game mode and sets in Edit Game. Define
the rule in your define stage with lib_helpers' rule definer, from a module both stages
require:

```luau
-- define/limits_rule.luau
return {
    name = "Example Limits",
    summary = "Sets how much work one Example gate run may do.",
    tags = "example limits steps",
    icon = "gauge",
    fields = {
        {
            name = "steps",
            type = "integer",
            default = 10000,
            min = 100,
            max = 1000000,
            displayName = "Steps Per Run",
            tooltip = "Steps of work one Example gate run may take before it fails.",
        },
    },
}

-- define/define.luau
require("@lib_helpers/define/rules").define("example", "limits", require("./limits_rule"))
```

`Rules.define(mod, id, spec)` defines the rule `<mod>:<id>`. `name`, `summary`, and the
optional `tags`, `tab`, `category`, `icon` (a Font Awesome icon name), and `hideInCatalog`
place it in the Edit Game rule catalog. Each field has a `name`, a `type` (such as
`"boolean"`, `"integer"`, `"number"`, or `"string"`), a `default`, a `displayName`, and an
optional `tooltip`; any other field settings, such as `min`, `max`, or `unit`, are copied
onto the field. Localization keys use your mod's namespace: the id, `<id>_summary`,
`<id>_tags`, `<id>_<field>` in lowercase, and `<id>_<field>_tip`.

`Helpers.rule(id, fields)` returns a function that gives the rule's values by field name,
for `fields`, a list of `{ name, default }` such as the spec's `fields`: the fields of the
game mode's rule while a host has added it, else the defaults. A field whose value has
another type than its default gives the default, and an integer comes back as a plain
number. The rule is looked up at most every half second; until then the function returns
the same frozen table. Calling it with `true` looks the rule up at once.

```luau
local limits = Helpers.rule("example:limits", require("../define/limits_rule").fields)
print(limits().steps) --> 10000, until a host adds the rule and changes Steps Per Run
```

A script can read the rule itself with
`GameMode.FindRule(Content.GameRule.Get("example:limits"))`, which is `nil` until a host
adds it, and its fields by name (`rule.steps`).

### `Helpers.quota(mod): quota`

A ledger of the bytes your mod holds for each gate, charged to the gate's owner. A
restricted owner's charges count against `ownerBytes` (32 MB) per owner, across all mods,
and `serverBytes` (512 MB) for all restricted owners; other owners' charges are only
counted. While `enforceLimits` is on, PUBLIC's charges count as one restricted owner's,
against `publicBytes` (32 MB), since every script and every player allowed to paste
without ownership adds to that one owner. Each mod's charges are its own. A quota is a
[handle](#handles) with these methods:

| Method | |
|---|---|
| `quota:set(c, bytes): (boolean, string?)` | Sets `c`'s charge to `bytes`. Returns `false` and the reason when the increase doesn't fit; the old charge then stays. |
| `quota:charge(c, bytes): (boolean, string?)` | Adds `bytes` to `c`'s charge, the same way. |
| `quota:release(c, bytes?)` | Releases `bytes` of `c`'s charge, or all of it. |
| `quota:used(c): number` | `c`'s charge. |

The charges of a removed gate are released by a sweep that runs a little once per tick, and
over every gate when a charge doesn't fit, so a mod only releases what it lets go of while
the gate stays.

```luau
local quota = Helpers.quota("my_mod")
local ok, why = quota:set(c, #text)
if not ok then
    return false, why -- "Over the memory quota: one owner's gates may hold 32 MB in all"
end
```

## Other helpers

### `Helpers.keep(key, make): any`

The value kept under `key`, made with `make()` the first time. A content reload of your mod
runs its modules again, but lib_helpers holds the value, so the next build of the mod gets
the same one: a value whose identity must last, such as a `NULL` that other mods hold, or a
table of state that a reload must find. Name the key after your mod (`"my_mod:null"`). A
table stays the same table, so a build can change what the last one left. Keep plain data,
frozen values, or handles: the value outlives the build that made it. A reload of
lib_helpers itself starts the kept values over. A key that isn't a string, a `make` that
isn't a function, or one that gives `nil` raises.

```luau
-- one NULL for every build of the mod
local NULL = Helpers.keep("my_mod:null", function()
    return table.freeze(setmetatable({}, table.freeze({ __tostring = function()
        return "NULL"
    end })))
end)
```

### `Helpers.hooks(): hooks`

A list of the hooks your module made, to disconnect them all at once. Use it for a function
that hooks things and may run again, or for hooks that end with something, such as a round.

`hooks:own(subscription)` keeps what `Observe`, `Intercept`, or `Guard` returned, and
returns it. `hooks:disconnect()` disconnects every hook in the list and empties it. A list is
a [handle](#handles).

```luau
local hooks = Helpers.hooks()

local function start()
    hooks:disconnect()
    hooks:own(Player.Joined:Observe(function(e)
        print(`{e.player.displayName} joined`)
    end))
    hooks:own(Player.Left:Observe(function(e)
        print(`{e.player.displayName} left`)
    end))
end
```

A content reload disconnects your mod's hooks by itself, and `disconnect` passes over them.
The game doesn't let a `Guard` or `Intercept` handler disconnect a hook: there, `disconnect`
raises the game's error and keeps the hooks for the next call, so put it in `task.defer`. For
hooks that end when a game rule is removed, the game has `rule:Own(subscription)`.

### `Helpers.messageAll(text)`

Sends `text` to every player's chat with its markup, which `announce` shows as plain text. It
writes nothing in the log. Escape text that players wrote with
[`escapeMarkup`](#helpersescapemarkups-string).

```luau
local name = Helpers.escapeMarkup(player.displayName)
Helpers.messageAll(`<color="ff0">{name}</> won the round`)
```

### `Helpers.optional(ok, api): any`

The API of an optional dependency, or `nil` when the world doesn't load that mod. Pass it
the results of `pcall(require, path)`, called in your own module: `require` resolves the
path against the module that calls it, and the dependency must be in your `bundle.json`.

```luau
local Regex = Helpers.optional(pcall(require, "@regex/server/api"))
if Regex then
    print(Regex.new("b+", ""):exec("abbbc")[0]) --> bbb
end
```

### `Helpers.isStackOverflow(err): boolean`

Whether `err` is the error a recursion too deep for Luau raises ("stack overflow", or "C
stack overflow" through a metamethod or a C function). A parser for nested input can catch
it with `pcall` and fail with a reason of its own.

```luau
local ok, tree = pcall(parseNested, text) -- your own recursive parser
if not ok then
    error(if Helpers.isStackOverflow(tree) then "Input nests too deeply" else tree, 0)
end
```

### `Helpers.logger(prefix?, options?): (message) -> ()`

A function that prints the message, after `[prefix] ` when you give a prefix. The game
already starts every line a mod prints with `[<modId>]`, so leave the prefix out, or use it
to name a part of your mod: `Helpers.logger("keep")("deleted 3")` shows as
`[my_mod] [keep] deleted 3`. The same message again within the window is only counted, and
the next time it prints, the line ends `(and <n> more times)`.

| Option | | |
|---|---|---|
| `window` | number? | Seconds a repeated message stays quiet (default 10). |
| `print` | function? | The print function to use. |

## Tests

Each mod can register in-game tests, and a `$` line in chat runs them. A global set in one
`$` line lasts until the next world load:

```luau
$ require("@lib_helpers/server/api").test("json")
$ H = require("@lib_helpers/server/api")
$ H.test("json")
$ H.testAll({ "lib_crypto" })
```

[Test mods](https://mods.brickadia.dev/modding/testing.html#3-in-game-tests) shows how a mod
adds its tests. Writing them is under [Test helpers](testing.md): the run a mod's tests get
(`T.describe`, `T.it`, `T.check`, `T.expect`, and `T.spawn`) and the helpers of
`server/test`.

### Run tests

#### `Helpers.addTests(modId, load, options?)`

Registers a mod's tests. `load` is called each time they run and returns the tests
function; put the call in the mod's `server.luau`:

```luau
Helpers.addTests("my_mod", function()
    return require("./tests")
end)
```

`options.timeout` is the time limit, in seconds, of a run whose own options give no
`timeout`, as when `Helpers.testAll` runs every mod. Give it to tests that take longer than
the default 60 seconds; the tests function gets it as `options.timeout`. A run's own
`timeout` still wins:

```luau
Helpers.addTests("my_mod_long", function()
    return require("./tests/long")
end, { timeout = 1200 })
```

`options.all = false` leaves the tests out of `Helpers.testAll`, for tests that only run in
a world built for them or take minutes. `Helpers.test` still runs them, and so does
`Helpers.testAll` when its `extra` names them:

```luau
Helpers.addTests("my_mod_world", function()
    return require("./tests/world")
end, { timeout = 900, all = false })
```

The game lets a mod require only the mods it depends on, so lib_helpers can't require a
mod's tests itself: the loader is a function of the mod's own, and its `require` runs as the
mod. The tests module loads only when the tests run.

#### `Helpers.test(modId, options?): string`

Runs one mod's tests and gives the summary, which a `$` line shows in chat:

```
my_mod: 12 passed, 0 failed in 2 ms
slowest: parse > nested 0.5 ms, parse > empty 0.1 ms, ...
```

The first line is `<modId>: N passed, M failed in T ms`, with `, K skipped` after the
counts when [`T.skip`](testing.md#runskipname-reason) skipped any; then come the first
failures as `describe > it: message`, each `it` failure with its time, the first skips as
`skipped describe > name: reason`, and then the five slowest `it`s. In chat, a summary line
with no failures shows in light green (`<color="afa">`), and one with failures, and each
failure, in light red (`<color="faa">`), as does `Helpers.testAll`'s total. The text the
call gives, and what an `announce` option gets, stay plain.
Each run starts from zero counts, so running a mod's tests again gives the same counts.

A run spreads over ticks, so the server keeps running while it does. The tests function
gets a few milliseconds of each tick (`budget`), and when they are used up the run waits for
the next tick at the start or end of an `it` or `describe`; it never waits inside an `it`,
inside `T.check`, or in code that can't wait, such as a `coroutine.wrap` or a metamethod.
Loading the tests module counts in the first tick's budget. The budget is per run: two runs
going at once each take their own, while the mods of one `Helpers.testAll` share one. A
run that ends in its first tick gives its summary at once. Otherwise
the call gives `<modId>: running` and `announce`s the summary when the run ends:

```
my_mod: 12 passed, 0 failed in 330 ms
```

An `it` or a stretch of `T.check`s between two of those points runs whole, so a slow one
still holds up its tick: split it into several to keep every tick short.

With `{ sync = true }` the run makes every call at once and gives the whole summary, for a
script that reads the result in the same call. One call that runs past about 30 seconds
trips the server's hang detector, so keep sync runs short. A run started in another run's
tests is sync unless its options say otherwise: in that run's tests function and anything
it calls, and in a task it started with `T.spawn`, before and after the task waits. In a
task the tests start some other way, such as `task.spawn`, a run is sync only until the
task first waits.

Tests that wait for later ticks in `T.spawn` give `<modId>: running` in either mode, then
`announce` their summary when they end. While a mod's tests run, another `Helpers.test` of
the same mod gives `<modId>: already running`. A mod with no tests registered gives
`<modId>: no tests (the mod isn't loaded, or registers none with Helpers.addTests)`.

A run ends early, with a failure, its summary announced, and its `T.spawn` tasks canceled,
when:

- it is still going `timeout` seconds after it started (60 by default), as when a
  `T.spawn` task never returns: `the run timed out: its tests ran past 60 s`;
- the mod registers its tests again, as a reload of its scripts does: `the mod reloaded
  during the run: its tests stopped`. A run whose tests function is running at the time
  stops at its next wait instead.

From then on the run's `describe`, `it`, `check`, `skip`, and `spawn` raise `the run has
ended`.

| Option | | |
|---|---|---|
| `show` | number? | Failures, and then skips, shown under the summary line (default 5 of each). |
| `slow` | number? | Milliseconds past which an `it` counts as slow: the summary line then says `, 2 slow` after the counts. A warning only; it doesn't change the counts. |
| `announce` | function? | Where the summary of a run that ends in a later tick goes. By default it goes to every player's chat, colored, and to the log. |
| `sync` | boolean? | Run every test in this call and give the whole summary (default `false`, or `true` in another run's tests, as above). |
| `budget` | number? | Milliseconds of each tick this run's tests function may take before the run waits for the next (default 4). |
| `timeout` | number? | Seconds a run may take before it ends with the failure `the run timed out` (default the `timeout` the mod registered its tests with, or 60). |

The options also go to the tests function, as its second argument.

#### `Helpers.testAll(extra?, options?): string`

Runs `Helpers.test` for every mod that registered tests, except those registered with
`all = false`, and gives each mod's summary line, with its time, then a total:
`total: 40 passed, 0 failed in 3 mods, 25 ms`, with `, 1 skipped` after the counts when
tests were skipped. Each id in `extra` gets a line even when it has no tests, and runs even
when it was registered with `all = false`.

The mods run one after another over ticks, in one budget a tick. The call gives the lines of
the mods that ended before it returned, then `testAll: running, 7 of 10 mods left; their
lines follow`, and announces each other mod's line as it ends, then the total. Until that
total is announced, even while the last mods wait in `T.spawn`, another `Helpers.testAll`
gives `testAll: already running`, in either mode.

With `{ sync = true }` every mod runs in this call. Mods whose tests wait in `T.spawn` show
`running` and the total says how many, as in `total: 40 passed, 0 failed in 3 mods, 25 ms
(1 still running)`; they announce their line when they end, and once the last one ends, the
total is announced again with every mod in it. A sync `Helpers.testAll` doesn't hold off
another one while its mods wait: in that one, each mod still running gives `<modId>:
already running`.

lib_helpers' own tests make gate runners with mod names that start with `test_`, so those
show in `Helpers.stats` after a run.
