# Test mods

There are three kinds of check, from quickest to slowest: a type check that needs no game, a
hot reload in a running game, and tests that run inside the server.

## 1. Type check

The [Brickadia language server](luau-setup.md#check-a-mod-from-the-command-line) checks a whole mod
against the game's API without starting the game:

```sh
cd Saved/Mods/my_mod
brickadia-luau-lsp analyze .
```

Each problem is one line with its file, line, and column. It catches misspelled API names,
wrong argument types, a define-stage call in a server script (or the other way around), and
unknown content ids. It reads the mod's own ids from its define scripts, so write each id as
a string in its `Define`, `Copy`, or `Derive` call (see
[Set up Luau](luau-setup.md#check-a-mod-from-the-command-line)).

## 2. Load it in a game

Run a local game or a dedicated server with the mod in `Saved/Mods` (link it with
`tools/install.py --link`, see [Install mods](../installing.md), so edits show up without
copying), and load a world that uses it.

- After you edit a script, run `br.Content.Reload` in the console to reload it in place
  instead of restarting. [Console commands](commands.md#hot-reload-or-world-load) says what a
  reload picks up.
- Watch the log. A define-stage error leaves the world with no mods at all.
  [Console commands](commands.md#log-lines-to-look-for) lists the lines to look for.
- To reload your mod or load a world without switching to the game, use the
  [remote console](remote-console.md).
- For gates, wire each one up and check its outputs. Then save the world, load it again and
  check that the wires and saved fields came back.

## 3. In-game tests

Tests that check results (known answers, edge cases, limits) and need nothing but the mod
go in its `server/tests/` folder, and anyone on the server can run them from chat. Tests that
need outside files, such as downloaded or generated corpora, a script in another language,
or a world built for them, go in the mod's `tests/` folder, which the game never loads and
`br.Content.Pack` leaves out.

`server/tests/` is packed with the mod like the rest of `server/`, but it loads only when the
tests run.

### Add tests to a mod

The mod depends on [lib_helpers](../mods/lib_helpers/README.md). `server/tests/init.luau`
returns a function that takes a test run and runs every check with it:

```luau
--!strict
-- server/tests/init.luau: my_mod's in-game tests.
local MyMod = require("./my_mod")

return function(T)
    local describe, it, expect = T.describe, T.it, T.expect

    describe("add", function()
        it("adds", function()
            expect(MyMod.add(2, 3)).toBe(5)
        end)
        it("adds negatives", function()
            expect(MyMod.add(-2, -3)).toBe(-5)
        end)
    end)
end
```

In `init.luau`, `./` paths start from `server/`, the folder that holds `tests/`, and
`@self/` paths from `tests/` itself: a larger suite keeps its files there and requires them
with `require("@self/vectors")`. A file in `tests/` other than `init.luau` uses `../` to
reach `server/`.

Then register the tests in `server/server.luau`:

```luau
local Helpers = require("@lib_helpers/server/api")

Helpers.addTests("my_mod", function()
    return require("./tests")
end)
```

A mod can require only the mods it depends on, so lib_helpers can't require your tests
itself: the function you hand it requires them as your mod.

The run, `T`, has `describe`, `it`, and `expect`, `T.check(name, ok, detail?)` for suites of
many small checks, and every other helper in [Test helpers](../mods/lib_helpers/testing.md).
It is a new run each time, so a second run gives the same counts.

The function runs as plain calls, which can't wait for later ticks. Checks that need a later
tick go in `T.spawn(fn)`, a task the run waits for:

```luau
T.spawn(function()
    task.wait()
    T.check("set on the next tick", MyMod.pending() == 0)
end)
```

### Run them from chat

A line that starts with `$` runs Luau, and an expression's value shows in chat. To test every
mod that has tests:

```luau
$ require("@lib_helpers/server/api").testAll()
```

To test one mod:

```luau
$ require("@lib_helpers/server/api").test("my_mod")
```

```
my_mod: 2 passed, 0 failed in 0 ms
slowest: add > adds 0.0 ms, add > adds negatives 0.0 ms
```

The first failures follow the first line, as `describe > it: message`. A global set in one
`$` line lasts until the next world load, so keep the API in one:

```luau
$ H = require("@lib_helpers/server/api")
$ H.test("my_mod")
$ H.testAll()
```

A run spreads over ticks, a few milliseconds of each, so the server keeps running while a
long suite does. It waits for the next tick only at the start or end of an `it` or
`describe`, never inside an `it`. A run that ends in its first tick gives its summary at
once; a longer one, or one that uses `T.spawn`, gives `my_mod: running` and announces its
summary in chat when it ends. A run still going after 60 seconds, such as one whose
`T.spawn` task never returns, ends with a failure and announces its summary.
`H.testAll()` runs every mod that registered tests, one after another, and gives a line per
mod and a total, announced as they end.

A slow `it`, or a long stretch of `T.check`s outside any `it`, still runs whole and holds up
its tick, so split long work into several `it`s or `describe`s.
[Test helpers](../mods/lib_helpers/testing.md#runs-over-ticks) shows how.

A script that needs the summary in the same call passes `{ sync = true }`:
`H.test("my_mod", { sync = true })` runs every test at once and gives the whole summary.
One Luau call that runs longer than about 30 seconds trips the server's hang detector and
shuts the server down, so keep sync runs short. [lib_helpers' API](../mods/lib_helpers/api.md#tests)
has the other options, such as `{ slow = 5 }` to count each `it` slower than 5 ms as a
warning.

## 4. Try it on a server people play on

- A hot reload is kinder than a restart, but it still ends what runs from your scripts, such as a round.
- Split long work into short pieces. A check that takes a second freezes the game for everyone for that
  second. This function counts the visible bricks of a big build, and lets the game go on every 3
  milliseconds:

  ```luau
  --!strict
  local function countVisible()
      local world = Game.globalGrid
      local count, started = 0, os.clock()
      for _, brick in if world then world:Bricks() else {} do
          if brick.visible then
              count += 1
          end
          if os.clock() - started > 0.003 then
              task.wait()
              started = os.clock()
          end
      end
      print(count, "visible bricks")
  end

  task.spawn(countVisible)
  ```

- Give a check that runs again and again an end: `task.every(1, fn, 60)` runs it 60 times.
- Bots can stand in for players: let your mod's list of who plays take extra characters. Test with 1
  player and with many, since the numbers that work for one rarely work for the other
  ([Balance it while people play](gamemodes.md#balance-it-while-people-play)).
- Players can see your mod's Lua errors in chat. A player's own log has them as `Lua Error`.
