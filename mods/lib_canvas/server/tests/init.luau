--!nonstrict
-- lib_canvas's in-game tests. Helpers.test("lib_canvas") runs them; server.luau registers them.
return function(T)
	require("@self/core")(T)
	require("@self/frame")(T)
	require("@self/present")(T)
	require("@self/rule")(T)
end
