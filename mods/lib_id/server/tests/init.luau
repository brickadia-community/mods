--!nonstrict
-- lib_id's in-game tests. Helpers.test("lib_id") runs them; server.luau registers them.
return function(T)
	require("@self/vectors")(T)
	require("@self/examples")(T)
	require("@self/properties")(T)
	require("@self/rule")(T)
end
