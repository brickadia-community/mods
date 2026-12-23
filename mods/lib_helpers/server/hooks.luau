--!nonstrict
-- Hook lists: the hooks a module made, so that it can disconnect them all, as before it
-- makes them again.

local Handle = require("./handle")

local Hooks = {}
Hooks.__index = Hooks

-- what a hook list's handle shows
local HOOK_NAMES = { "own", "disconnect" }

function Hooks.new()
	return Handle.of(setmetatable({ subs = {} }, Hooks), HOOK_NAMES)
end

-- Keeps sub, the subscription Observe, Intercept, or Guard returned, and returns it.
function Hooks:own(sub: any): any
	if sub then
		table.insert(self.subs, sub)
	end
	return sub
end

local function disconnect(sub)
	-- a content reload disconnects the hooks of the mod it reloads
	if sub.alive then
		sub:Disconnect()
	end
end

-- Disconnects every hook in the list and empties it. The game refuses that inside a Guard
-- or Intercept handler: the hooks it refuses stay in the list, and the refusal is raised
-- once the others are done.
function Hooks:disconnect()
	local subs = self.subs
	self.subs = {}
	local refused = nil
	for _, sub in subs do
		local ok, err = pcall(disconnect, sub)
		if not ok then
			table.insert(self.subs, sub)
			refused = refused or err
		end
	end
	if refused then
		error(refused, 0)
	end
end

return Hooks
