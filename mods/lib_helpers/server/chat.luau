--!nonstrict
-- Chat lines for more than one player.

local alive = require("./components").alive

local Chat = {}

local function send(player, text: string)
	player:Message(text)
end

-- Sends text to each of players. One it can't be sent to doesn't keep it from the others:
-- a player who is gone is passed over, and any other error is raised once all had their turn.
function Chat.sendTo(players: { any }, text: string)
	local failed = nil
	for _, player in players do
		local ok, err = pcall(send, player, text)
		if not ok and alive(player) then
			failed = failed or err
		end
	end
	if failed then
		error(failed, 0)
	end
end

-- Sends text to every player's chat, with its markup.
function Chat.messageAll(text: string)
	Chat.sendTo(Game.Players(), text)
end

return Chat
