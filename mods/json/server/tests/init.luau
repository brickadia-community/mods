--!nonstrict
-- json's in-game tests. Helpers.test("json") runs them; server.luau registers them.
return function(T)
	require("@self/smoke")(T)
	require("@self/rule")(T)
end
