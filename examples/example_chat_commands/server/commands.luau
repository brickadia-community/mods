--!strict
-- The chat command handlers. Each one gets the player and the parsed arguments, and
-- returns the reply and whether everyone should see it.

local UNITS_PER_STUD = 10

local function plural(n: number, word: string): string
	return if n == 1 then `1 {word}` else `{n} {word}s`
end

local function where(player: Player): (string, boolean?)
	local character = player.character
	if not character then
		return "You have no character right now.", false
	end
	local p = character.position
	return string.format(
		"You are at %.1f, %.1f, %.1f studs.",
		p.x / UNITS_PER_STUD,
		p.y / UNITS_PER_STUD,
		p.z / UNITS_PER_STUD
	),
		false
end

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

local function count(_player: Player, args): (string, boolean?)
	local what = string.lower(args.what)
	if what == "bricks" then
		local total = 0
		for _, grid in Game.Grids() do
			total += grid.count
		end
		return `{plural(total, "brick")} in {plural(Game.gridCount, "grid")}.`, false
	elseif what == "entities" then
		return `{Game.entityCount} {if Game.entityCount == 1 then "entity" else "entities"}.`, false
	elseif what == "players" then
		return `{Game.playerCount} of {Game.maxPlayers} players online.`, false
	end
	return "Usage: /count bricks, /count entities, or /count players.", false
end

-- Replies to the player who ran the command, or to everyone. A command run from the
-- server console has no player, so it gets no reply.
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

local Commands: { [string]: (ChatCommandCalledEvent) -> () } = {
	where = handle(where),
	roll = handle(roll),
	count = handle(count),
}

return Commands
