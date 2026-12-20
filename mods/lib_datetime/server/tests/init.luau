--!nonstrict
-- lib_datetime's in-game tests. Helpers.test("lib_datetime") runs them; server.luau registers them.
return function(T)
	require("@self/docs")(T)
	require("@self/cases")(T)
	require("@self/oracle").suite(T)
	require("@self/sim").suite(T)
	require("@self/rule")(T)
end
