--!nonstrict
-- regex's in-game tests. Helpers.test("regex") runs them; server.luau registers them.
local Corpus = require("@self/corpus")

return function(T)
	T.describe("hand", function()
		Corpus.check(T, require("@self/hand"))
	end)
	T.describe("generated", function()
		Corpus.check(T, require("@self/gen"))
	end)
	require("@self/api")(T)
	require("@self/rule")(T)
end
