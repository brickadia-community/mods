--!strict
-- The ID gates, from gate_specs.luau, defined by lib_helpers' gate definer, and the ID Limits
-- rule, from limits_rule.luau.

local Gates = require("@lib_helpers/define/gates")

Gates.define("lib_id", require("./gate_specs"), { category = "Data - IDs" })

require("@lib_helpers/define/rules").define("lib_id", "limits", require("./limits_rule"))
