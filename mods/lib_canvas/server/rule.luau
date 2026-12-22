--!nonstrict
-- The Canvas gates' limits from the Canvas Limits rule (see ../define/limits_rule.luau): its
-- fields while a host has added it in Edit Game, else their defaults.

local Helpers = require("@lib_helpers/server/api")
local Rule = require("../define/limits_rule")

local read = Helpers.rule("lib_canvas:limits", Rule.fields)
local last, limits

-- The limits in the units the gates work in: the same table until the rule is looked up
-- again, at most every half second. Calling it with true looks the rule up at once.
return function(fresh: boolean?)
	local r = read(fresh)
	if r ~= last then
		last = r
		limits = table.freeze({
			gateSeconds = r.gateMs / 1000,
			commandSeconds = r.commandMs / 1000,
			meshSeconds = r.meshMs / 1000,
			brickChanges = r.brickChanges,
			textBytes = r.textBytes,
		})
	end
	return limits
end
