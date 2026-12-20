--!nonstrict
-- The Train Settings rule's values (see ../define/settings_rule.luau): its fields while a
-- host has added it in Edit Game, else their defaults. The same frozen table comes back
-- until the rule is looked up again, at most every half second; calling it with true looks
-- the rule up at once.

local Helpers = require("@lib_helpers/server/api")
local Rule = require("../define/settings_rule")

return Helpers.rule("train_signals:settings", Rule.fields)
