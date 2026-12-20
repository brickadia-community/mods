--!nonstrict
-- lib_pack's in-game tests. Helpers.test("lib_pack") runs them; server.luau registers them.
return function(T)
	require("@self/core")(T)
	require("@self/rule")(T)
end
