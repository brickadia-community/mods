--!nonstrict
-- lib_helpers' in-game tests. Helpers.test("lib_helpers") runs them; server.luau
-- registers them.
return function(T)
	require("@self/smoke")(T)
	require("@self/runner")(T)
	require("@self/all")(T)
	require("@self/skips")(T)
end
