--!strict
-- The Big Numbers gates, from gate_specs.luau through lib_helpers' gate definer, and the Big
-- Number Limits rule, from limits_rule.luau.

local Gates = require("@lib_helpers/define/gates")

local MOD = "lib_bignum"

Gates.define(MOD, require("./gate_specs"), { category = "Math - Big Numbers" })

require("@lib_helpers/define/rules").define(MOD, "limits", require("./limits_rule"))
