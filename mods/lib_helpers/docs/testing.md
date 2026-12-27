# Test helpers

`require("@lib_helpers/server/test")` gives the helpers that test scripts share: a rig
that places and wires logic gates in a world, stand-ins for gate fields and Vars, small
checks (deep equality, value text, hex, a protected call, a pass and fail counter, and seeded
random generators), and [`describe`, `it`, and `expect`](#describe-it-and-expect) for tests
written in the style of Jest. The source is [`server/test.luau`](../server/test.luau).

A console eval can require it, and so can a script in any mod. A mod's in-game tests get a
run of it from [`Helpers.test`](api.md#tests); lib_helpers loads it only when tests run.
[Test mods](../../../docs/modding/testing.md) covers where test scripts live and how to
run them.

## Example

This places a mod gate and a base Add gate high above the world, wires them, pulses the
gate, and checks what the Add gate reads. It runs in a task, since a console eval can't
wait for ticks.

```luau
local Test = require("@lib_helpers/server/test")
local rig = Test.rig(60000)
local place, wire = rig.place, rig.wire
local tally = Test.checks()

rig.clear(-100, -100, 400, 100, 50)
local gate = place("my_mod:double_gate", 0, 0)
local add = place("B_1x1_Gate_Expr_MathAdd", 40, 0)
add.inputB = 0
wire(gate, "Output", add, "inputA")
local pulse = rig.trigger(gate, 0, 40)

task.spawn(function()
    local rand = Test.random(1234)
    for _ = 1, 50 do
        local n = rand(1000)
        gate.Input = n
        pulse:Exec()
        task.wait(0.1)
        tally.check("double " .. n, Test.eq(add.output, n * 2), Test.show(add.output))
    end
    print(tally.report("[my_mod] gates", `({rig.wires} wires, {#rig.fails} failed)`))
end)
return "started"
```

The log then has a line like `[my_mod] gates: 50 passed, 0 failed (3 wires, 0 failed)`.

## World rigs

### `Test.rig(z, grid?)`

A rig places bricks on one grid (the world's by default) at height `z`. Its functions
are plain closures, so a suite can take them out (`local place = rig.place`).

| Field | |
|---|---|
| `rig.place(asset, x, y, z?)` | Places a brick and returns its first component, the gate. |
| `rig.brick(asset, x, y, z?, size?)` | Places a brick, replacing any brick at that spot, and returns the brick. `size` sets a resizable brick's size. |
| `rig.at(x, y, z?)` | The brick at that spot, or nil. |
| `rig.clear(x0, y0, x1, y1, dz)` | Deletes every brick from (x0, y0, z - dz) to (x1, y1, z + dz). |
| `rig.wire(src, out, dst, in)` | Wires `src`'s output `out` to `dst`'s input `in`. Returns whether it connected. |
| `rig.trigger(gate, x, y)` | Places a base Map Var Set gate and its Map Var at (x, y) and (x, y + 10), wired to the gate's Exec. Returns the Set gate: its `Exec()` fires the gate once. |
| `rig.wires` | How many wires the rig connected. |
| `rig.fails` | A line for each wire it couldn't connect, with both ports and the reason. |

`z` defaults to the rig's height. `asset` is anything `Test.asset` finds.

### `Test.asset(name)`

The brick asset with this id (`"B_1x1_Gate_Variable_Map"`, `"sql:query_gate"`) or
this runtime name. Errors if there is none.

### `Test.component(brick, typeName?)`

The component on a brick whose type name is `typeName`, else one whose type name contains
it, or the brick's first component. Errors with the type names the brick has.

### `Test.port(list, name)`

The port called `name` in `component.type.inputs` or `component.type.outputs`: an exact
match first, then one that differs only in case. Errors with the names it has.

## Stand-ins

For code that reads and writes gate fields, a test can skip the world.

### `Test.stand(fields)`

A stand-in gate component. Reads and writes go to the `fields` table. Returns the stand-in
and a `counts` table: `counts.exec` counts writes of `ExecOut = true` and `counts.busy`
writes of `Busy = true`.

```luau
local gate, counts = Test.stand({ Input = "abc", Failed = false })
myGate.run(gate)
assert(counts.exec == 1, "Exec Out fires once")
```

### `Test.var(kind, value)`

A stand-in Array Var or Map Var: `{ type = { name = kind }, value = value }`, with `kind`
such as `"ArrayVar"` or `"MapVar"`.

## Checks

| Function | |
|---|---|
| `Test.eq(a, b)` | Whether `a` and `b` are equal: the same type (an integer is not a number), tables compared key by key all the way down, and NaN equal to NaN. |
| `Test.show(v)` | Text for a value, to compare or to put in a note: strings quoted, integers as plain numbers (so `5i` and `5` show the same), tables as `{key=value,...}` sorted by key. |
| `Test.message(e)` | An error's text: its `message` field when it is a table with one, else `tostring(e)`. |
| `Test.try(f, ...)` | Calls `f(...)` protected. Gives `true` and `f`'s results, or `false` and the error's message. |
| `Test.hex(s, max?)` | The bytes of `s` in lowercase hex, two digits each; only the first `max` bytes when given. |
| `Test.checks(max?)` | A pass and fail counter; see below. |
| `Test.random(seed, divisor?)` | A seeded generator; see below. |
| `Test.seeded(seed, i)` | A seeded generator for one case of many; see below. |

### `Test.checks(max?)`

Returns a counter with `passed`, `failed`, and `notes`:

- `check(name, ok, detail?)` counts one check and returns `ok`. A failure keeps the note
  `FAIL name: detail`, for the first `max` failures (10 by default; `math.huge` keeps them
  all).
- `note(line)` keeps a line of its own among the notes, such as a measurement.
- `report(label, extra?)` gives `label: N passed, M failed`, then `extra` after a space,
  then the notes, one per line, and how many more failed than it kept.

### `Test.random(seed, divisor?)`

Returns `rand` and `pick`. `rand(n)` gives a whole number from 1 to n and `pick(list)`
an element of the list, the same ones on every run with the same seed. It steps the C
library's linear congruential generator and uses the state's bits from 16 up. `divisor`
1 uses all of them, as some older suites do; its low bits repeat quickly.

### `Test.seeded(seed, i)`

A generator for case `i` of a suite. The same `seed` and `i` give the same values on every
run, whatever other cases ran, so any range of cases can run in an eval of its own and a
failure names a case that can run again by itself:

```luau
for i = from, to do
    local r = Test.seeded(20270115, i)
    local s = r.bytes(r.int(0, 300))
    tally.check("case " .. i, decode(encode(s)) == s)
end
```

It steps a 32-bit linear congruential generator, and `r.int` takes the high bits of two
steps, so it covers ranges up to 2^42.

| Field | |
|---|---|
| `r.u32()` | A whole number from 0 to 2^32 - 1. |
| `r.int(lo, hi)` | A whole number from `lo` to `hi`. |
| `r.chance(p)` | `true` with probability `p`. |
| `r.pick(list)` | An element of `list`. |
| `r.bytes(n)` | A string of `n` random bytes. |
| `r.text(n, words)` | Words from the list joined by spaces, cut to at most `n` bytes of whole UTF-8 characters. |

## describe, it, and expect

For checks that read as sentences, in the style of Jest. A mod's in-game tests get them on
the run that [`Helpers.test`](api.md#tests) passes in:

```luau
-- server/tests/init.luau
return function(T)
    local describe, it, expect = T.describe, T.it, T.expect

    describe("string", function()
        it("sub keeps the first bytes", function()
            expect(string.sub("abc", 1, 2)).toBe("ab")
            expect(string.sub("abc", 1, 5)).toHaveLength(3)
        end)
        it("format refuses text for %d", function()
            expect(function()
                string.format("%d", "x")
            end).toThrow("number expected")
        end)
        it("find gives nil when there is no match", function()
            expect(string.find("abc", "z")).toBeNil()
            expect(string.find("abc", "b")).never.toBeNil()
        end)
    end)
end
```

`Helpers.test("my_mod")` then gives `my_mod: 3 passed, 0 failed in 0 ms` and the slowest
`it`s. A console eval makes a run of its own with `Test.new()` and ends with the control's
`report`, which prints `3 passed, 0 failed`:

```luau
local Test = require("@lib_helpers/server/test")
local T, control = Test.new()
T.it("adds", function()
    T.expect(1 + 1).toBe(2)
end)
control.report()
```

### `Test.new(): (run, control)`

A run of tests with counts of its own, and its [controls](#the-runs-controls). The run's
`describe`, `it`, `check`, and `skip` count into it alone, so two runs never mix, and running
the same tests on a new run gives the same counts. A run also has every other `Test` function
(`T.expect`, `T.rig`, `T.eq`, and so on). `Helpers.test` makes a new run each time, and the
run it hands to a mod's tests has no controls: only `Helpers.test` ends, pauses, and
reports it.

The run that `Test.new()` gives has the controls too, as deprecated names that older
scripts call (`run.report()`, `run.counts()`, and the others). Use the second result
instead.

### `run.describe(name, fn)`

Runs `fn`, with `name` added to the path that failures show. A raise in `fn` outside an
`it` counts as one failure. A run that spreads over ticks may wait for the next tick at its
start and end (see [Runs over ticks](#runs-over-ticks)).

### `run.it(name, fn)`

Runs one test, timed with `os.clock()`. It passes unless `fn` raises, as a failed `expect`
does. Either way it is counted under the describe path and the suite goes on. A failure's
line ends with its time, as in `codec > empty: toBe: expected "", received nil (0.1 ms)`. A
run that spreads over ticks may wait for the next tick at its start and end, never in `fn`.

### `run.check(name, ok, detail?)`

Counts one check without a function: a pass when `ok` is truthy, else a failure named
`name` under the describe path, with `detail` after it. Returns `ok`. Suites with many
small checks use it in place of an `it` each; checks aren't timed.

### `run.skip(name, reason?)`

Counts one test as skipped, neither passed nor failed, for a test that can't run where it
is, such as one that needs a world built for it. The summary says how many were skipped, as
in `my_mod: 12 passed, 0 failed, 1 skipped in 40 ms`, and lists each one under the
failures as `skipped <describe path> > <name>: <reason>`:

```luau
local cars = findTestCars()
if #cars == 0 then
    T.skip("the train runs", "load world my_test_world and run them again")
    return
end
```

### `run.spawn(fn, ...)`

Runs `fn(...)` in a task that the run waits for, for tests that wait for later ticks
(`task.wait()`). A raise in it counts as one failure. The tests function itself runs as plain
calls, which can't wait, so library calls in it don't wait for later ticks either; a tests
function that waits outside `run.spawn` fails, and never goes on past the wait.
`Helpers.test` reports the run once every task it spawned has ended, or when it ends early
(see [Tests](api.md#tests)), which cancels the tasks.

### `run.later(): done`

Marks the run as waiting, for work that ends in a callback rather than a task: call `done()`
once when it ends. `run.spawn` uses it.

### The run's controls

The second result of `Test.new()`: what runs the tests calls, never the tests themselves.

| Control | |
|---|---|
| `control.counts(): (passed, failed, failures)` | The passed and failed counts so far, and the failure lines. |
| `control.skips(): { string }` | The line of each `run.skip` so far. |
| `control.times(): (seconds, its)` | The seconds since the run began, and each `it` as `{ "describe > it", seconds }`, slowest first. Timing never changes the counts. |
| `control.report(print?)` | Prints one line, `<n> passed, <m> failed` (with `, <k> skipped` when any were), then each failure and each skip on a line of its own, with `print` or the function given. Returns the passed and failed counts, and starts the counts again. |
| `control.waiting(): boolean` | Whether a `run.later` is still waiting. |
| `control.whenDone(fn)` | Calls `fn` once no `run.later` is waiting: now, if none is. |
| `control.owns(thread): boolean` | Whether `thread` is a task of `run.spawn`'s that hasn't returned. `Helpers.test` uses it to make a run started in such a task sync. |
| `control.close()` | Ends the run: cancels the tasks of `run.spawn` that haven't returned, and from then on `describe`, `it`, `check`, `spawn`, and `later` raise `the run has ended`. `Helpers.test` calls it once it has the summary. |
| `control.onPause(fn)` | Sets the function that runs at the start and end of each `it` and `describe` that isn't inside an `it`, or `nil` for none. `Helpers.test` uses it to wait for the next tick there. |

### Runs over ticks

`Helpers.test` runs the tests function a few milliseconds a tick (its `budget` option, 4 by
default, counted from before the tests module loads), so the server keeps running while a
long suite does. Each run has a budget of its own; the mods of one `Helpers.testAll` share
one. When a tick's time is used up,
the run waits for the next tick at the start or end of an `it` or `describe`, and only where
the tests function itself is running and can wait. It never waits:

- inside an `it`, a `describe` inside an `it`, or `run.check`;
- inside a `coroutine.wrap` or another coroutine of the test's own, a metamethod, or a
  callback such as `table.sort`'s.

So a test body never sees a tick go by, and code that refuses to wait, such as a database
transaction, runs whole. Between two `it`s, though, other gates and tasks run, so a test that
needs no tick to pass between two steps keeps them in one `it`.

The time between two of those points runs whole too. A slow `it`, or a long stretch of
`run.check`s outside any `it`, holds up its tick: split it into several `it`s, or put each
part of a long loop of checks in a `describe` of its own. A part can do its work in the
`describe` and check the results after it, so the checks keep their names:

```luau
for _, case in CASES do
    local got
    T.describe(case.name, function()
        got = slowWork(case.input)
    end)
    T.check(case.name, got == case.want, tostring(got))
end
```

With `{ sync = true }`, `Helpers.test` makes every call at once instead, and gives the whole
summary.

### `Test.describe`, `Test.it`, `Test.check`, and `Test.report`

Deprecated: make a run with `Test.new()` instead. These count into one run that the module
keeps for every caller, so the counts of two scripts mix until one of them calls
`Test.report`.

### `Test.expect(value)`

Returns the matchers for `value`. A matcher that doesn't hold raises a message that names
it, the expected value, and the received value (through `Test.show`), such as
`toBe: expected 4, received 5`. `.never` negates any of them, as in
`expect(x).never.toBe(y)`, since `not` is a Luau keyword.

| Matcher | Holds when the value |
|---|---|
| `toBe(x)` | `== x`, with NaN equal to NaN. |
| `toEqual(x)` | is `Test.eq` to `x`. |
| `toBeNil()` | is nil. |
| `toBeTruthy()`, `toBeFalsy()` | is anything but `nil` and `false`, or is one of them. |
| `toBeCloseTo(x, digits?)` | is a number within half of 10^-digits of `x` (`digits` is 2 by default). |
| `toContain(x)` | is a string holding the text `x`, or a list holding an element that is `toBe` `x`. |
| `toHaveLength(n)` | is a string or table whose `#` is `n`. |
| `toThrow(text?)` | is a function that raises, with a message containing `text` when given. |

## Timing

`Helpers.test` times each run from start to end and each `it` with `os.clock()`, and puts
the times in the summary:

```
my_mod: 12 passed, 0 failed in 2 ms
slowest: parse > nested 0.5 ms, parse > empty 0.1 ms, ...
```

- The first line ends with the run's time: `in 332 ms`.
- Each `it` failure ends with its time.
- `slowest:` lists the five slowest `it`s.
- With `{ slow = ms }`, each `it` slower than that counts as slow, a warning that the first
  line gives after the counts: `my_mod: 12 passed, 0 failed, 2 slow in 2 ms`.
- `Helpers.testAll` gives each mod's first line, with its time, and the total time.

Timing never changes the passed and failed counts.
