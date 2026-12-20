--!nonstrict
-- lib_bignum's in-game tests. Helpers.test("lib_bignum") runs them; server.luau registers them.
return function(T)
	require("@self/core")(T)
	require("@self/rule")(T)
end
