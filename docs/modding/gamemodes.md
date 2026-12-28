# Make a game mode

A game mode is a set of rules and teams that a world is played with. Many modes need no script at all:
the game has rules for rounds, time limits, lives, scores, and healing. A mod adds what those don't
cover, and ships the mode so that others can use it.

[Items, bots, and effects](gameplay.md) and [Change the terrain](terrain.md) cover the parts that a
mode is made of.

## Start with the game's own rules

Look through the rules in Edit Game before you write your own. These come up often, with the names that
they have in a mode's files and in scripts:

| You want | Rules |
|---|---|
| Rounds, and a time limit | `BRGameModeRule_Rounds`, `BRGameModeRule_TimeLimit` |
| A round that ends when a side is out | `BRGameModeRule_EndIfTeamsWiped`, `BRGameModeRule_EndIfPlayersWiped` |
| Scores, kills, and lives | `BRGameModeTeamRule_TrackScore`, `_TrackKills`, `_TrackLives` |
| Healing over time, or endless ammo | `BRGameModeTeamRule_HealthRegeneration`, `_InfiniteAmmo` |
| Speed and jumping | `BRGameModeTeamRule_EnhancedBrickadians` |
| Keep or drop items at death | `BRGameModeTeamRule_KeepInventory`, `_DropOnDeath` |
| First person only | `BRGameModeTeamRule_ControlMode` |
| Who is hostile to whom | `BRGameModeTeamRule_ConsiderTeamFriendly`, `_ConsiderTeamHostile` |

A script finds one with `Content.GameRule.Get("BRGameModeRule_Rounds")`, and `Content.GameRule.All()`
lists them all.

## Files

A mod ships its mode in a `gamemode/` folder:

```
gamemode/
  manifest.json              the list of team files
  settings.json              the mode's name and settings
  rules/gamemode.json        the rules for everyone
  teams/unaffiliated.json    players without a team, and their rules
  teams/000.json             a team of your own
```

`manifest.json` names the file of each team that you add, without `.json`. It can be an empty list:

```json
{ "FormatVersion": 4, "TeamFiles": ["000", "001"] }
```

`rules/gamemode.json` lists the rules for the whole mode, the game's and your own:

```json
[
    { "Class": "/Script/Brickadia.BRGameModeRule_Rounds", "Properties": {} },
    { "Class": "my_mod:settings", "Properties": {} }
]
```

Each file in `teams/` has a team's settings, and the rules for its players:

```json
{
    "TeamName": "Red",
    "TeamColor": { "R": 214, "G": 48, "B": 49, "A": 255 },
    "PlayerRespawnTime": 5,
    "InventoryMode": "InventoryOnly",
    "StartingInventory": [],
    "Rules": [
        { "Class": "/Script/Brickadia.BRGameModeTeamRule_KeepInventory", "Properties": {} }
    ]
}
```

- `teams/unaffiliated.json` is always needed, also when everyone has a team. Without it, a world with the
  mode doesn't load: `its payload is malformed or incomplete`.
- A setting that is misspelled or has the wrong type is ignored without a message, so check each one in
  the game.

## A world keeps its own copy

A world saves the game mode inside its own file and reads it from there. The mod's `gamemode/`
folder is only where a world gets it from:

- A change to the mod's `gamemode/` files does nothing in a world that already has the mode. If a new
  setting or team doesn't show up, this is why. The world needs the new files too.
- If your mode needs a map, publish a world with it next to the mod.
- If the world is missing something that the mode needs, such as a spawn or terrain, say so in chat and
  don't start.

[Worlds and mods](worlds.md#what-a-world-keeps-of-its-own) lists what else a world has a copy of.

## Know when your mode is on

Your scripts run in every world that loads the mod, whichever mode is on. Look for your game rule to know
whether it's yours:

```luau
--!strict
local rule = assert(Content.GameRule.Get("my_mod:settings"))
local on = false

local function start()
    task.delay(1, function()
        if not on and GameMode.FindRule(rule) then
            on = true
            print("the mode is on")
        end
    end)
end

rule.Added:Observe(start)
start()

rule.Removed:Observe(function()
    task.delay(1, function()
        if on and not GameMode.FindRule(rule) then
            on = false
            print("the mode is off")
        end
    end)
end)
```

The second look a moment later matters: changing the rule's settings in Edit Game can remove the rule and
add it again, which shouldn't end the game. The `start()` in between is for a hot reload, when the rule is
already there.

When the mode is off, put back all that it changed.

## Rounds

The game can run the rounds for you. A script says who won, and the next round starts by itself after a
short wait. The Rounds rule makes several rounds into one match. Without it, each round is a match of its
own, and the round number stays at 1.

```luau
--!strict
local function win(team: Team)
    if GameMode.isRunning and not GameMode.isRoundTransition then
        GameMode.WinTeam(team)
    end
end

GameMode.RoundStarted:Observe(function(ev)
    print("round", ev.round, "starts")
end)

GameMode.RoundResolved:Observe(function(ev)
    print("round", ev.round, "is decided", ev.result)
end)
```

- `GameMode` also has `WinPlayer`, `WinTeams`, `WinPlayers`, and `DrawRound`. `NextRound(true)` goes to
  the next round at once, and `Reset()` goes back to the first.
- A win runs `RoundResolved` and `RoundEnded` right away. `RoundStarted` follows after the wait, once
  everyone has respawned.
- To decide a round when its time is up, use `GameMode.TimeUp:Intercept`, and `ev:Cancel()` to skip what
  the rule would do.

If your mode doesn't fit into rounds, such as one that goes on until everybody leaves, keep track of
it yourself.

### Clean up between rounds

A new round respawns the players. Bricks and bots from your scripts stay, and so do leaderboard values.
Reset what your mode has changed:

- **Everything you placed or spawned**: bricks, loose grids, bots, and sounds.
- **What players have**: items, health, resources, and rules of their own.
- **The screen**: every display text you sent.
- **Scores** that count for one round.
- **The ground**, if your mode digs or builds with terrain. `Terrain.world:ClearEdits()` puts it all back,
  and also takes away what players dug themselves.

### Pieces that were saved

The game saves the world by itself now and then, also in the middle of a round, with every brick and
grid your mode has placed so far. The next time the world loads, they are back, and your scripts don't
know them. Delete them before the first round. Pieces that a script places have no owner, and if you
also make them indestructible, you can tell them from what players built:

```luau
--!strict
local function clearSaved()
    local world = Game.globalGrid
    for _, brick in if world then world:Bricks() else {} do
        if brick.ownerId == 0 and brick.indestructible then
            brick:Delete()
        end
    end
    for _, grid in Game.Grids() do
        local first = grid ~= world and grid.ownerId == 0 and grid:Bricks()[1]
        if first and first.indestructible then
            grid:Delete()
        end
    end
end
```

Call it once, after `Game.Loaded`. Make sure that your map has no such bricks of its own.

## Players

### Teams

```luau
--!strict
local function split()
    local red, blue = GameMode.Team("Red"), GameMode.Team("Blue")
    for i, player in Game.Players() do
        player:SetTeam(if i % 2 == 0 then red else blue)
    end
end
```

- Teams come from the mode's files. A script can find them and move players between them, but can't make
  a new one.
- Different teams are hostile to each other, and players on the same team aren't. The unaffiliated team is
  the exception: it's hostile to everyone, itself included. If all players are on one side, give them a
  team, or cancel the damage between them.
- `SetTeam` respawns the player. Pass `false` after the team to leave them where they are.
- Bots without a team are unaffiliated too. Give them one with `bot:SetTeam(team)`.
- `BRGameModeRule_AutoSort` in `rules/gamemode.json` puts players on teams. With `"TeamSwitchPolicy": "NotAllowed"`
  in its `Properties`, they can't change teams themselves, except those with the permission to always switch.
  The same line in `settings.json` does nothing. `Player.TeamChanged` tells you when someone moved.

To choose for yourself who can hurt whom, cancel the damage:

```luau
--!strict
Character.Damage:Intercept(function(ev)
    local hurt: any = ev.entity
    local by = ev.attackerPlayer
    if by and hurt.player and hurt.player ~= by and hurt.team == by.team then
        ev:Cancel()
    end
end)
```

### Count who plays

`#Game.Players()` counts everyone on the server, also those who build or only watch. If something depends
on how many play, such as votes, team sizes, or when to start, count the ones who do:

```luau
--!strict
local function playing(): { Character }
    local out = {}
    for _, player in Game.Players() do
        local character = player.character
        local building = player.team ~= nil and player.team.isBuilder
        if character and character.alive and not character.dead and not building then
            table.insert(out, character)
        end
    end
    return out
end
```

- A player who just died has no living character until they respawn. Decide whether they still count.
- Leave players in builder mode, and those who fly (`character.isFlying`), out of anything that moves
  players.
- People join and leave at any moment. Decide what someone who joins late gets, and what happens when
  the last player of a team leaves.

### Respawning

Set the wait with `PlayerRespawnTime` in the team file. Don't hold players back by canceling
`Player.PreRespawn`: that puts them in spectator, and the game tries again about once a second, which
resets their camera each time.

A new character takes no damage for about the first second. `character:Damage` returns `0` until
then.

### Kill feed

A rule on each team hides the messages about who died, for a mode where a lot dies:

```luau
--!strict
local noFeed = assert(Content.GameRule.Get("BRGameModeTeamRule_RestrictedDeathNotifications"))

local function hideFeed()
    for _, team in GameMode.Teams() do
        team:AddRule(noFeed)
    end
end
```

Any other team rule can be added the same way. Keep what `AddRule` returns, and hand it to
`team:RemoveRule` when your mode ends.

## Explosions and bricks

`settings.json` says what explosions do to bricks and terrain. This lets them blow holes into builds, but
not into the ground:

```json
{
    "GameModeName": "My Mode",
    "DestructionPreset": "Custom",
    "Destruction": {
        "bExplosionsCarveBricks": true,
        "bExplosionsDigTerrain": false,
        "FloatingGroups": "BreakOffAsGrids",
        "DestroyedBricks": "Deleted",
        "bWorldGridDestructible": true
    }
}
```

- `"FloatingGroups": "BreakOffAsGrids"` lets a cut-off piece of a build fall as a whole. It needs
  `"DestroyedBricks": "Deleted"`, so broken bricks don't come back in the next round.
- `bWorldGridDestructible` set to `false` keeps everything that stands in the world whole, and only
  vehicles and other loose grids break.
- In a world with terrain, leaving it on also lets blasts break the trees that grow there, each into a
  lot of loose bricks.
- `brick.indestructible = true` keeps single bricks whole.

## Balance it while people play

Numbers that feel right alone are wrong with 5 players, and wrong again with 30. Keep them all in one
module, with functions to change them, and you can try new ones without a reload:

```luau
--!strict
-- server/tuning.luau
local values: { [string]: number } = {
    pointsToWin = 10,
    pickupSeconds = 30,
}

local api = {}

function api.set(name: string, value: number)
    assert(values[name], `no value named {name}`)
    values[name] = value
end

return setmetatable(api, {
    __index = function(_, name: string): number
        return values[name]
    end,
})
```

Your scripts read `Tuning.pointsToWin`. From chat, with the permission to run Luau:

```luau
$ require("@my_mod/server/tuning").set("pointsToWin", 15)
```

The functions are needed because [a required table is frozen](sharing-code.md#required-tables-are-frozen):
writing to `Tuning.pointsToWin` from chat raises an error, and so does writing to any other table a
module returns. A changed value lasts until the script is loaded again, so copy the good ones into the
file. What a host should be able to change goes in your game rule, where Edit Game shows it.

Numbers that often have to grow or shrink with the number of players: how much is needed to win, how
often things appear, how long a round takes, and how many bots there are.

Also look at how players' games run, not only the server. Many bots that shoot and big effects slow
those down, even while the server runs at full speed.

## Tell players what is going on

- When something can't be done, say why, right where the player looks. "Your team already has the flag"
  is clear, and a click that does nothing gets reported as a bug.
- Show how to do the main thing until the player has done it once. Most people don't read a mod's page.
- Move players as rarely as you can, once at the start of a round. To them, each extra teleport looks
  like a bug.
- A click should do one thing. If using something and firing are both a click, see
  [Decide what a click does](gameplay.md#decide-what-a-click-does).
