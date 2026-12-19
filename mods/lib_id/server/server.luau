--!nonstrict
-- Third-party code and data (see docs/README.md, Credits):
-- tests/rfc9562.luau: RFC 9562 examples (IETF Trust): https://www.rfc-editor.org/rfc/rfc9562

local Helpers = require("@lib_helpers/server/api")
local Gates = require("./gates")

Gates.start(Helpers)

Helpers.addTests("lib_id", function()
	return require("./tests")
end)
