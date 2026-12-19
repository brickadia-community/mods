--!strict
-- Mods that depend on lib_helpers load its gate definer in their define stage with
-- require("@lib_helpers/define/gates"), and its rule definer with
-- require("@lib_helpers/define/rules"). lib_helpers' own content is one hidden rule for its
-- tests.

require("./rules").define("lib_helpers", "test_rule", require("./test_rule"))
