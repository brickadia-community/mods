--!strict
-- The Regex gates, from gate_specs.luau, defined by lib_helpers' gate definer.

local Gates = require("@lib_helpers/define/gates")

Gates.define("regex", require("./gate_specs"), { category = "Text - Regex" })
