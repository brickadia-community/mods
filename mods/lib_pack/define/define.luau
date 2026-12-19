--!strict
-- The Pack gates, from gate_specs.luau, defined by lib_helpers' gate definer.

local Gates = require("@lib_helpers/define/gates")

Gates.define("lib_pack", require("./gate_specs"), { category = "Data - Encoding" })
