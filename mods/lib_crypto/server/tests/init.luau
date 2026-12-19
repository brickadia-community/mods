--!nonstrict
-- lib_crypto's in-game tests. Helpers.test("lib_crypto") runs them; server.luau registers them.
return function(T)
	require("@self/vectors")(T)
end
