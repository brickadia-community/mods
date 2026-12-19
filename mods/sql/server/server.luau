--!nonstrict
-- Third-party code and data (see docs/README.md, Credits):
-- db_functions.luau's UTF-8 reader and round(), db_compile.luau's sum(), db_dates.luau (the
--   date and time functions), and db_json.luau's json_error_position: ported from SQLite
--   (public domain, with a blessing in place of a license): https://sqlite.org/copyright.html
-- db_functions.luau's asinh(), acosh(), and atanh(): the formulas of fdlibm (Sun
--   Microsystems' permission notice): https://www.netlib.org/fdlibm/; the notice is above
--   them there and in LICENSES/fdlibm.txt
-- db_json.luau's json_patch(): RFC 7396 (IETF Trust): https://www.rfc-editor.org/rfc/rfc7396
-- ../tests/save_sum.luau and ../tests/every_gate_print.luau: FNV-1a (public domain):
--   http://www.isthe.com/chongo/tech/comp/fnv/
-- json, regex, lib_pack, lib_datetime, and lib_id are called through their APIs, not copied;
--   each credits its own sources

local Helpers = require("@lib_helpers/server/api")
local Sql = require("./api")
local Gates = require("./gates")

-- REGEXP and the regexp_ functions use regex, json(), json_extract(), -> and the other
-- JSON functions use json, compressed pages and compress() use lib_pack, the date and time
-- functions use lib_datetime, and uuid(), uuid7(), and ulid() use lib_id, when they are
-- loaded; without them those fail with a message that says so
Sql.setRegex(Helpers.optional(pcall(require, "@regex/server/api")))
Sql.setJson(Helpers.optional(pcall(require, "@json/server/api")))
Sql.setPack(Helpers.optional(pcall(require, "@lib_pack/server/api")))
Sql.setDatetime(Helpers.optional(pcall(require, "@lib_datetime/server/api")))
Sql.setId(Helpers.optional(pcall(require, "@lib_id/server/api")))

Gates.start(Helpers)

Helpers.addTests("sql", function()
	return require("./tests")
end)
