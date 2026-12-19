--!strict
-- Pack.null and Pack.cbor.undefined. They live in their own file because
-- br.Content.Reload runs only the files that changed: a file that never changes keeps its
-- tables, so a value decoded after a reload still equals the Pack.null a mod fetched before
-- it. Keep this file as it is.

local NULL_MT = {
	__pack = "null",
	__tostring = function()
		return "null"
	end,
}
local UNDEFINED_MT = {
	__pack = "undefined",
	__tostring = function()
		return "undefined"
	end,
}

return {
	null = table.freeze(setmetatable({}, NULL_MT)),
	undefined = table.freeze(setmetatable({}, UNDEFINED_MT)),
}
