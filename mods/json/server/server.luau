--!nonstrict
-- Third-party code and data (see docs/README.md, Credits):
-- query.luau's prelude and jq_paths.luau: jq (MIT): https://github.com/jqlang/jq; the notice
--   is at the top of both files and in LICENSES/jq.txt

local Helpers = require("@lib_helpers/server/api")
local Gates = require("./gates")
local Json = require("./api")

-- test, match, capture, scan, splits, sub and gsub use regex when it is loaded;
-- without it they fail with a message that says so
Json.setRegex(Helpers.optional(pcall(require, "@regex/server/api")))

Gates.start(Helpers)

Helpers.addTests("json", function()
	return require("./tests")
end)
