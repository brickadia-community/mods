--!strict

local Commands = require("./commands")

for name, handler in Commands do
	local command = assert(Content.ChatCommand.Get(`example_chat_commands:{name}`))
	command.Called:Observe(handler)
end
