--!nonstrict

local Helpers = require("@lib_helpers/server/api")
local Gates = require("./gates")

Gates.start(Helpers)

Helpers.addTests("lib_bignum", function()
	return require("./tests")
end)
