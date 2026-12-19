--!nonstrict
-- Third-party code and data (see docs/README.md, Credits):
-- deflate.luau: miniz (MIT): https://github.com/richgel999/miniz; the notice is at the top of
--   deflate.luau
-- inflate.luau, deflate.luau's matcher and level table, and flate.luau's error messages:
--   zlib (zlib License): https://zlib.net/zlib_license.html; the notice is at the top of
--   inflate.luau and deflate.luau and in LICENSES/zlib.txt
-- tests/core.luau: RFC 8949 examples (IETF Trust): https://www.rfc-editor.org/rfc/rfc8949

local Helpers = require("@lib_helpers/server/api")
local Gates = require("./gates")

Gates.start(Helpers)

Helpers.addTests("lib_pack", function()
	return require("./tests")
end)
