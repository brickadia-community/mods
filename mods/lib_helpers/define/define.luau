--!strict
-- Mods that depend on lib_helpers load its gate definer in their define stage with
-- require("@lib_helpers/define/gates"), and its rule definer with
-- require("@lib_helpers/define/rules"). lib_helpers' own content is the Luau Helpers Limits
-- rule and one hidden rule for its tests.

local Rules = require("./rules")

Rules.define("lib_helpers", "limits", require("./limits_rule"))
Rules.define("lib_helpers", "test_rule", require("./test_rule"))
