--!nonstrict
-- Third-party code and data (see docs/README.md, Credits):
-- re_tables.luau's Unicode tables: Unicode Character Database (Unicode License v3):
--   https://www.unicode.org/license.txt; the notice is also in LICENSES/Unicode.txt
-- re_parser.luau's parser: V8 (BSD-3-Clause): https://v8.dev; the notice is at the top of
--   re_parser.luau and in LICENSES/V8.txt

local Helpers = require("@lib_helpers/server/api")
local Gates = require("./gates")

Gates.start(Helpers)

Helpers.addTests("regex", function()
	return require("./tests")
end)
