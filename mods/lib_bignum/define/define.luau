--!strict
-- The Big Numbers gates, from gate_specs.luau through lib_helpers' gate definer.

local Gates = require("@lib_helpers/define/gates")

local MOD = "lib_bignum"

Gates.define(MOD, require("./gate_specs"), { category = "Math - Big Numbers" })
