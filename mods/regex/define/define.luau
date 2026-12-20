--!strict
-- The Regex gates, from gate_specs.luau, defined by lib_helpers' gate definer, and the Regex
-- Limits rule, from limits_rule.luau.

local Gates = require("@lib_helpers/define/gates")

Gates.define("regex", require("./gate_specs"), { category = "Text - Regex" })

require("@lib_helpers/define/rules").define("regex", "limits", require("./limits_rule"))
