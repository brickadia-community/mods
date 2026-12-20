--!strict
-- The Pack gates, from gate_specs.luau, defined by lib_helpers' gate definer, and the Pack
-- Limits rule, from limits_rule.luau.

local Gates = require("@lib_helpers/define/gates")

Gates.define("lib_pack", require("./gate_specs"), { category = "Data - Encoding" })

require("@lib_helpers/define/rules").define("lib_pack", "limits", require("./limits_rule"))
