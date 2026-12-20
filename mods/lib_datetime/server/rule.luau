--!nonstrict
-- The Time gates' limits from the Date Time Limits rule (see ../define/limits_rule.luau): its
-- fields while a host has added it in Edit Game, else their defaults.

local Helpers = require("@lib_helpers/server/api")
local Rule = require("../define/limits_rule")

local read = Helpers.rule("lib_datetime:limits", Rule.fields)
local last, limits

-- The limits in the units the gates work in: the same table until the rule is looked up
-- again, at most every half second. Calling it with true looks the rule up at once.
return function(fresh: boolean?)
	local r = read(fresh)
	if r ~= last then
		last = r
		limits = table.freeze({
			tickSeconds = r.gateMs / 1000,
			triggerSeconds = r.triggerMs / 1000,
			firesPerTick = r.firesPerTick,
			catchUpSeconds = r.catchUpSeconds,
		})
	end
	return limits
end
