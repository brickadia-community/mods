--!strict
-- The chat commands. The game parses and checks each command's arguments, lists the
-- command in /help, and runs the Called hook in server/server.luau.

local function text(key: string, source: string)
	return NSLOCTEXT("example_chat_commands", key, source)
end

Content.ChatCommand.Define("example_chat_commands:where", {
	name = "where",
	description = text("where_desc", "Tells you where you are, in studs."),
})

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

Content.ChatCommand.Define("example_chat_commands:count", {
	name = "count",
	description = text("count_desc", "Counts the bricks, entities, or players in the world."),
	fields = {
		{
			name = "what",
			type = "string",
			displayName = text("what", "What"),
			tooltip = text("what_tip", "bricks, entities, or players"),
		},
	},
})
