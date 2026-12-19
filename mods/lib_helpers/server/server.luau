--!nonstrict
-- Loads the API at startup, so its tasks belong to lib_helpers. Mods that depend on
-- lib_helpers get the same table with require("@lib_helpers/server/api").

local Helpers = require("./api")

Helpers.addTests("lib_helpers", function()
	return require("./tests")
end)
