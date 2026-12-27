# Intro to Brickadia Luau

Brickadia runs Luau on the server, and you can type it straight into chat. A chat message that
starts with `$` runs as Luau, and the result comes back to you in chat. It is the quickest way
to learn the game's API: look at a brick, ask what it is, change it, and see what happens.

This page is a set of short lines to paste into chat, grouped by topic. After them come two
ways to keep your own functions around: a helpers file, and a small mod that adds `/commands`
for every player.

## Permissions

`$` lines only run for players who have the **Execute Lua** permission
(`BR.Permission.ExecuteLua`). Everyone else gets "You do not have permission to execute Lua."
The starting roles (Default, Moderator, Admin) don't have it, so check your server's roles and
give it to one first:

1. In game, open the server's **Edit Roles** menu. You need to be the host, or hold the
   permission to edit roles.
2. Pick a role, or make a new one such as "Lua", and set **Execute Lua** to allowed.
3. Give that role to a player, in the same menu or from the server console:
   `br.Permissions.GrantRole <role> <player>`. `br.Permissions.RevokeRole <role> <player>`
   takes it away again.

The server keeps its roles in `Saved/Server/RoleSetup2.json`. A role with the permission lists
`{ "name": "BR.Permission.ExecuteLua", "state": "Allowed" }` under its `permissions`.

Give the permission only to people you trust with the whole server. A `$` line can do anything
a mod can: delete any build, move any player, or stop the server. One call that runs longer
than about 30 seconds trips the game's hang detector and shuts the server down.

## How `$` lines work

```text
$ 1 + 1
```

Chat answers `2`. A few rules cover the rest:

- An expression prints its value. `$ 7 // 2, 7 % 2` prints both values, `3` and `1`.
- A statement prints `OK`, for example `$ x = 5`.
- An error prints `Error:` and the message. `$ 1 +` gives
  `Error: Expected identifier when parsing expression, got '1'`.
- One message is one chunk of code. Put several statements on one line, separated by
  spaces, and end with `return` to print a value: `$ local a = 2 return a * 3` gives `6`.
- Locals end with the message; globals stay. A global you set in one message is still
  there in the next one. A world load starts over with none.
- Tables print as an address (`table: 0x...`), so turn lists into text before printing
  them. The snippets below use `table.concat` for that.
- `print` writes to the server log. `announce(...)` sends a line to everyone's chat, shown
  as `[Lua]> ...`.

The `ctx` global describes you, the player who sent the message:

| Field | What it is |
|---|---|
| `ctx.player` | you, the player |
| `ctx.me` | your character, or nil while you have none |
| `ctx.targetBrick` | the brick under your crosshair, or nil |
| `ctx.targetEntity` | the entity under your crosshair, or nil |

The lines run in a REPL of their own on the server. It sees the whole game API and `Content`,
but not the variables inside mods.

The server console runs the same code: `br.Lua.Execute 1 + 1` logs `LogLuauRepl: 2`. From the
console `ctx`'s fields are all nil, so the lines that use `ctx` need you in game.

## Math and strings

Plain arithmetic. `//` divides and rounds down, `%` is the remainder, so this prints `3` and
`1`:

```text
$ 7 // 2, 7 % 2
```

The `math` library, and a random roll:

```text
$ math.sqrt(2) * 10
$ math.random(1, 6)
```

Formatting a number, and string methods:

```text
$ string.format("%.2f", math.pi)
$ ("brickadia"):upper()
$ #"brickadia"
$ string.rep("ab", 3)
```

Backticks make an interpolated string: the code in braces is filled in.

```text
$ `{2 + 2} studs`
```

Seconds since 1970, from the server's clock:

```text
$ os.time()
```

Statements, then a `return`, in one message:

```text
$ local t = {} for i = 1, 5 do t[i] = i * i end return table.concat(t, ", ")
```

## Your player and character

Your names. The display name is the one shown in chat; the user name is your account's:

```text
$ ctx.player.displayName
$ ctx.player.userName
```

Your roles, and whether you hold a permission:

```text
$ table.concat(ctx.player.roles, ", ")
$ ctx.player:HasPermission("BR.Permission.ExecuteLua")
```

Your character: where it is, in units (10 units make a stud), and its health:

```text
$ ctx.me.position
$ ctx.me.health
```

Make yourself twice as big, then back to normal:

```text
$ ctx.me.scale = 2
$ ctx.me.scale = 1
```

How many players are online, and their names. These two work from the console too:

```text
$ Game.playerCount
$ local names = {} for _, p in Game.Players() do table.insert(names, p.displayName) end return table.concat(names, ", ")
```

## The target brick

Aim at a brick, then ask about it. The brick itself, its asset, and its half size along each
axis in units (a 1x1 plate is 5, 5, 2):

```text
$ ctx.targetBrick
$ ctx.targetBrick.asset.name
$ ctx.targetBrick.type.halfSize
```

Where it is in its grid, its color and its material:

```text
$ ctx.targetBrick.position
$ ctx.targetBrick.color
$ ctx.targetBrick.material
```

Who owns it. Bricks placed by a script belong to PUBLIC:

```text
$ Game.BrickOwner(ctx.targetBrick.ownerId).displayName
```

How many components it carries (a gate has one, a plain brick none):

```text
$ #ctx.targetBrick.components
```

Change it. Lua skips build trust, so this works on anyone's brick: change only your own, and
read its color first so you can set it back. A color takes red, green and blue from 0 to 255,
or a hex string:

```text
$ ctx.targetBrick.color = ByteColor(255, 0, 0)
$ ctx.targetBrick.color = ByteColor("#3080ff")
```

Hide it and show it again:

```text
$ ctx.targetBrick.visible = false
$ ctx.targetBrick.visible = true
```

`ctx.targetEntity` works the same way for an entity you aim at, such as a character or a
physics object:

```text
$ ctx.targetEntity
$ ctx.targetEntity.position
```

## Grids, entities and content

Bricks on the global grid, and the number of grids (vehicles and microchips have their own):

```text
$ Game.globalGrid.count
$ Game.gridCount
```

The number of each kind of brick on the global grid. This reads every brick, so it is slow
on a big build:

```text
$ local t = {} for _, b in Game.globalGrid:Bricks() do t[b.asset.name] = (t[b.asset.name] or 0) + 1 end local s = {} for name, n in t do table.insert(s, `{name} x{n}`) end return table.concat(s, ", ")
```

Bricks within 10 studs (100 units) of you, and the first one found (in game):

```text
$ #Game.globalGrid:InSphere(ctx.me.position, 100)
$ Game.globalGrid:FindInSphere(ctx.me.position, 100)
```

Entities and characters. Characters count players and bots alike:

```text
$ Game.entityCount
$ Game.characterCount
$ local t = {} for _, e in Game.Entities() do table.insert(t, tostring(e)) end return table.concat(t, ", ")
```

Content: everything the game and its mods define. Each kind has `Get(id)` and `All()`:

```text
$ #Content.BrickAsset.All()
$ Content.BrickAsset.Get("PB_DefaultBrick")
$ Content.Weapon.Get("base:weapons/pistol")
$ local t = {} for _, w in Content.Weapon.All() do table.insert(t, w.name) end return table.concat(t, ", ")
```

`name` is the id that `Get` takes, so the last line lists every weapon id you can use.

Game rules: the game mode, the rules in force, and every rule type there is:

```text
$ GameMode.name
$ local t = {} for _, r in GameMode.Rules() do table.insert(t, r.type.name) end return table.concat(t, ", ")
$ local t = {} for _, r in Content.GameRule.All() do table.insert(t, r.name) end return table.concat(t, ", ")
```

## Timers

`task.delay(seconds, function, ...)` calls the function later with the values after it. Chat
first shows the timer (`thread: 0x...`), and the message comes three seconds later:

```text
$ task.delay(3, announce, "Three seconds later.")
```

A countdown: three timers and a fourth for "Go!":

```text
$ for i = 3, 1, -1 do task.delay(4 - i, announce, i) end task.delay(4, announce, "Go!")
```

`task.every(seconds, function, count)` repeats. Always give it a count, so it stops:

```text
$ task.every(1, function(run) announce(`Tick {run}`) end, 3)
```

Keep a timer in a global to cancel it:

```text
$ timer = task.delay(30, announce, "You won't see this.")
$ task.cancel(timer)
```

`ctx` changes with every message, so copy what a timer needs into a local first. This grows
you for five seconds (in game). The check matters: your character can die before the timer
runs.

```text
$ local me = ctx.me me.scale = 2 task.delay(5, function() if me.alive then me.scale = 1 end end)
```

## Globals

A global keeps its value from one message to the next. Send the first line twice, then the
second:

```text
$ clicks = (clicks or 0) + 1
$ clicks
```

The second line prints `2`. A local is gone after its message, so this prints `nil`:

```text
$ local temp = 5
$ temp
```

Save a spot and come back to it later (in game):

```text
$ home = ctx.me.position
$ ctx.me.transform = Transform(home, ctx.me.transform.rotation)
```

## Hooks

A hook runs your function each time something happens in the game. `Observe` returns a
subscription; keep it in a global so you can undo it. This announces every player who joins:

```text
$ joins = Player.Joined:Observe(function(ev) announce(ev.player.displayName .. " joined.") end)
```

And this every death, for players and bots:

```text
$ deaths = Character.Died:Observe(function(ev) announce(if ev.player then `{ev.player.displayName} died.` else "A bot died.") end)
```

Undo them with `Disconnect`. `alive` tells you whether one is still connected:

```text
$ joins:Disconnect()
$ deaths:Disconnect()
$ joins.alive
```

A hook made from chat stays until you disconnect it or the world loads again. If you lose the
global that held it, the hook keeps running until the next world load.

## Your own functions

There are two ways to keep your own functions around between messages:

| | Helpers file | Chat commands mod |
|---|---|---|
| Who can use it | players with Execute Lua | every player |
| How you call it | `$ names(Content.Weapon.All())` | `/roll 2 6` |
| Loaded by | `br.Lua.ExecuteScript` in the console, again after each world load | the world, like any mod |
| Good for | developer tools: inspecting, testing, fixing things by hand | features for players |

`$` is a developer tool for people you trust with the server. Anything players should be able
to do belongs in a `/command`, where your code decides what they may do.

### Helpers file

`br.Lua.ExecuteScript <name>.luau` runs a file from `Saved/Luau/` in the same REPL as `$`
lines, so the globals it sets can be called from chat. Save this as
`Saved/Luau/helpers.luau`:

```luau
-- Helpers for $ lines in chat. Load them once with:
--   br.Lua.ExecuteScript helpers.luau

-- The names in a list of objects, joined with commas. field picks which
-- name: "name" (the default) for content, "displayName" for players.
function names(list: { any }, field: string?): string
    local out = {}
    for _, item in list do
        table.insert(out, tostring(item[field or "name"]))
    end
    return table.concat(out, ", ")
end

-- The online player whose display name contains text, ignoring case.
function findPlayer(text: string): Player?
    local wanted = string.lower(text)
    for _, player in Game.Players() do
        if string.find(string.lower(player.displayName), wanted, 1, true) then
            return player
        end
    end
    return nil
end

-- The global grid's bricks within studs of a position.
function bricksNear(position: Vector3, studs: number): { Brick }
    local grid = assert(Game.globalGrid)
    return grid:InSphere(position, studs * 10, 1000)
end

-- One line about a brick: its asset, size in studs, color and owner.
function brickInfo(brick: Brick): string
    local half = brick.type.halfSize
    local owner = Game.BrickOwner(brick.ownerId)
    return string.format(
        "%s, %g x %g x %g studs, %s, owned by %s",
        brick.asset.name,
        half.x / 5,
        half.y / 5,
        half.z / 5,
        tostring(brick.color),
        if owner then owner.displayName else "nobody"
    )
end

-- Moves a character to a position, keeping the way it faces.
function teleport(character: Character, position: Vector3)
    character.transform = Transform(position, character.transform.rotation)
    character.velocity = Vector3(0, 0, 0)
end

print("helpers loaded: names, findPlayer, bricksNear, brickInfo, teleport")
```

Load it from the server console:

```text
br.Lua.ExecuteScript helpers.luau
```

The log shows `helpers loaded: ...` and `LogLuauRepl: OK`. The name must include `.luau`
(without it: "Error: Failed to read file."), and the file must be inside `Saved/Luau/`
(`../` gives "Error: Path escapes Saved/Luau directory."). Subfolders of `Saved/Luau/` are
fine.

Then, in chat:

```text
$ names(Content.Weapon.All())
$ names(Game.Players(), "displayName")
$ names(GameMode.Teams())
$ findPlayer("exam")
$ brickInfo(ctx.targetBrick)
$ #bricksNear(ctx.me.position, 10)
$ teleport(ctx.me, ctx.me.position + Vector3(0, 0, 100))
```

`findPlayer` prints the first player whose name contains "exam", or nil. The last three lines
need you in game; the last one lifts you 10 studs. A world load clears the REPL, so run
`br.Lua.ExecuteScript helpers.luau` again after one.

### Chat commands mod

For players, write a mod. The game handles chat commands for you: a mod declares each one
in its define stage with `Content.ChatCommand.Define`, and the game parses and checks the
arguments, lists the command in `/help`, and replies with the usage when the arguments are
wrong. The mod's server script only handles a call once it is valid.

The example mod is
[`examples/example_chat_commands`](https://github.com/brickadia-community/mods/tree/main/examples/example_chat_commands).
It adds three commands:

| Command | Reply |
|---|---|
| `/where` | your position in studs, to you only |
| `/roll 2 6` | rolls 2 dice with 6 sides each and tells everyone: `ExamplePlayer rolled 2d6: 4 + 4 = 8`. `/roll` alone rolls one 6-sided die; up to 20 dice of 2 to 1000 sides. `/dice` does the same |
| `/count bricks`, `/count entities`, `/count players` | the count, to you only |

To write it yourself, [create a mod](../modding/create-a-mod.md) named
`example_chat_commands`. It has three files: `define/define.luau`, `server/server.luau`, and
`server/commands.luau`.

#### Declare the commands

`define/define.luau` declares each command. `name` is what players type after the `/`, and
`fields` are its arguments, in order:

```luau
Content.ChatCommand.Define("example_chat_commands:roll", {
    name = "roll",
    description = text("roll_desc", "Rolls dice and tells everyone the result."),
    aliases = { "dice" },
    fields = {
        {
            name = "count",
            type = "integer",
            default = 1,
            min = 1,
            max = 20,
            displayName = text("count", "Dice"),
            tooltip = text("count_tip", "How many dice to roll."),
        },
        {
            name = "sides",
            type = "integer",
            default = 6,
            min = 2,
            max = 1000,
            displayName = text("sides", "Sides"),
            tooltip = text("sides_tip", "How many sides each die has."),
        },
    },
})
```

`text` is a small function at the top of the file that calls `NSLOCTEXT("example_chat_commands",
key, source)` for the translatable text. With this one definition the game:

- fills in the defaults, so `/roll` is one 6-sided die and `/roll 3` is three;
- refuses `/roll 99` with `Argument 'Dice' must be between 1 and 20.`;
- answers `/roll x` with the usage line, `/Roll [Dice?] [Sides?] - Rolls dice and tells everyone
  the result.`;
- lists `/roll` in `/help`, and `/help roll` shows each argument's tooltip;
- runs the same command for `/dice`, without a second line in `/help`.

`/where` has no fields. `/count` has one `string` field with no default, so `/count` alone
gets the usage line. A field can also be `boolean`, `number`, `Player` (a player's name or
the start of it), or a struct like `Vector3`. To limit a command to admins, list a
permission such as `"BR.Permission.EditGameMode"` in `permissions`. The game's Chat commands
guide, in the API docs ([API docs](../modding/api-docs.md)), lists every option.

#### Handle the calls

`server/commands.luau` holds one function per command. Each takes the player and the parsed
arguments, keyed by field name, and returns the reply and whether everyone should see it:

```luau
local function roll(player: Player, args): (string, boolean?)
    local count = integer.tonumber(args.count)
    local sides = integer.tonumber(args.sides)
    local rolls = {}
    local total = 0
    for i = 1, count do
        local value = math.random(1, sides)
        rolls[i] = tostring(value)
        total += value
    end
    local result = if count == 1 then rolls[1] else `{table.concat(rolls, " + ")} = {total}`
    return `{player.displayName} rolled {count}d{sides}: {result}`, true
end
```

An `integer` field arrives as an `integer`, a type of its own, so `integer.tonumber` turns it
into a plain number first. The function doesn't check the numbers: the game already did.

`handle` turns such a function into a handler for the command's `Called` hook. A command run
from the server console has no player, so it gets no reply:

```luau
local function handle(run: (Player, any) -> (string, boolean?))
    return function(ev: ChatCommandCalledEvent)
        local player = ev.player
        if not player then
            return
        end
        local reply, toEveryone = run(player, ev.args)
        if toEveryone then
            announce(reply)
        else
            player:Message(reply)
        end
    end
end
```

`player:Message` sends a chat line only that player sees; `announce` sends it to everyone.
`server/server.luau` hooks each one up to its command:

```luau
--!strict

local Commands = require("./commands")

for name, handler in Commands do
    local command = assert(Content.ChatCommand.Get(`example_chat_commands:{name}`))
    command.Called:Observe(handler)
end
```

To add a command, declare it in `define/define.luau`, write its function, and add it to the
table `commands.luau` returns. Add the mod to your world ([Worlds and mods](../modding/worlds.md)),
or install the finished example ([Install an example](README.md#install-an-example)). After
editing a function, run `br.Content.Reload`. A new command, or a change to a command's
fields, needs the world loaded again.
