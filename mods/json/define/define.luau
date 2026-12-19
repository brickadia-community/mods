--!strict
-- The JSON gates, from gate_specs.luau, defined by lib_helpers' gate definer.

local Gates = require("@lib_helpers/define/gates")

Gates.define("json", require("./gate_specs"), { category = "Text - JSON" })
