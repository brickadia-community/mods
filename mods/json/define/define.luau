--!strict
-- The JSON gates, from gate_specs.luau, defined by lib_helpers' gate definer, and the JSON
-- Limits rule, from limits_rule.luau.

local Gates = require("@lib_helpers/define/gates")

Gates.define("json", require("./gate_specs"), { category = "Text - JSON" })

require("@lib_helpers/define/rules").define("json", "limits", require("./limits_rule"))
