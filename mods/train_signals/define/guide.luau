--!strict
-- The /trains chat command: a short guide to the mod, one page per topic. The game lists
-- it in /help; server/guide.luau shows the pages.

local Texts = require("./texts")

Content.ChatCommand.Define("train_signals:trains", {
	name = "trains",
	description = NSLOCTEXT("train_signals", "trains_command", Texts.trainsCommand),
	rawArgs = true,
})
