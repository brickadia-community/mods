--!nonstrict
-- sql's in-game tests. Helpers.test("sql") runs them; server.luau registers them. They use
-- in-memory databases and stand-ins for components: the checks that need Map Var bricks,
-- placed gates or a world stay in tests/, except a SQL Table Storage brick's table across a
-- save and load (storage.luau).
return function(T)
	T.describe("regress", function()
		require("@self/regress")(T.check, nil, nil, T.describe)
	end)
	T.describe("schema", function()
		require("@self/schema")(T.check, T.describe)
	end)
	T.describe("transactions", function()
		require("@self/transactions")(T.check)
	end)
	T.describe("constraints", function()
		require("@self/constraints")(T.check)
	end)
	T.describe("keys", function()
		require("@self/keys")(T.check)
	end)
	T.describe("lookups", function()
		require("@self/lookups")(T.check)
	end)
	T.describe("triggers", function()
		require("@self/triggers")(T.check)
	end)
	T.describe("extras", function()
		require("@self/extras")(T.check)
	end)
	T.describe("positions", function()
		require("@self/positions")(T.check)
	end)
	T.describe("compile", function()
		require("@self/compile")(T.check)
	end)
	T.describe("gates", function()
		require("@self/gates")(T.check, T.spawn)
	end)
	T.describe("regex", function()
		local R = require("@self/regex")()
		if R.noRegex > 0 then
			-- every case needs the regex mod, which this world doesn't load
			return
		end
		for _, r in R.results do
			T.check(r[1], r[2], r[3])
		end
		local one, many = R.budget[1], R.budget[2]
		T.check("the step budget allows one row", one[1] == true, tostring(one[2]))
		T.check(
			"the step budget stops 400 rows",
			many[1] == false and string.find(tostring(many[2]), "query too large", 1, true) ~= nil,
			tostring(many[2])
		)
	end)
	require("@self/rule")(T)
	require("@self/storage")(T)
end
