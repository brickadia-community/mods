--!nonstrict
-- How a scan's groups of joined grids become trains: which train each group goes on as, and
-- the splits, merges, and removals it reports. The grids here are names and the followers
-- plain tables, so no world is needed.

local Trains = require("../trains")

return function(T)
	local describe, it, expect = T.describe, T.it, T.expect

	-- a fresh set of trains, with scan(groups) to bring it up to date
	local function yard()
		local y = { trains = {}, log = {}, last = 100 }
		-- groups: { seq, follower, ... } each
		function y.scan(groups)
			local list = {}
			for _, g in groups do
				local fs = table.move(g, 2, #g, 1, {})
				table.insert(list, { seq = g[1], grids = { "grid" .. g[1] }, followers = fs })
			end
			table.clear(y.log)
			Trains.regroup(y.trains, list, function()
				y.last += 1
				return y.last
			end, function(what, a, b)
				table.insert(y.log, `{what} {a.id}{if b then " " .. b.id else ""}`)
			end)
			return table.concat(y.log, ", ")
		end
		function y.ids()
			local out = {}
			for id, t in y.trains do
				expect(t.id).toBe(id)
				table.insert(out, `{id}:{#t.followers}`)
			end
			table.sort(out)
			return table.concat(out, " ")
		end
		return y
	end
	local a, b, c, d, e = {}, {}, {}, {}, {}

	describe("train ids", function()
		it("names a new train after its lowest grid", function()
			local y = yard()
			expect(y.scan({ { 3, a, b }, { 5, c }, { 6 } })).toBe("")
			expect(y.ids()).toBe("3:2 5:1")
		end)
		it("keeps the train when its lowest grid is removed", function()
			local y = yard()
			y.scan({ { 3, a, b, c } })
			local train = y.trains[3]
			train.station = "Depot"
			local version = train.version
			expect(y.scan({ { 4, b, c } })).toBe("")
			expect(y.ids()).toBe("3:2")
			expect(y.trains[3] == train and train.station == "Depot").toBe(true)
			expect(train.version > version).toBe(true)
			expect(train.grids[1]).toBe("grid4")
		end)
		it("keeps the train when a car with a lower grid is coupled on", function()
			local y = yard()
			y.scan({ { 3, a, b } })
			local train = y.trains[3]
			local version = train.version
			expect(y.scan({ { 2, a, b } })).toBe("")
			expect(y.trains[3] == train and train.version == version).toBe(true)
		end)
		it("gives the id to the part with the train's grid when it splits", function()
			local y = yard()
			y.scan({ { 3, a, b, c } })
			expect(y.scan({ { 3, a }, { 4, b, c } })).toBe("split 4 3")
			expect(y.ids()).toBe("3:1 4:2")
		end)
		it("gives it to the part with the most followers once that grid is gone", function()
			local y = yard()
			y.scan({ { 3, a, b, c, d } })
			y.scan({ { 4, b, c, d } })
			expect(y.scan({ { 4, b }, { 5, c, d } })).toBe("split 4 3")
			expect(y.ids()).toBe("3:2 4:1")
		end)
		it("never gives two trains one id", function()
			local y = yard()
			y.scan({ { 3, a, b } })
			-- grid 3 leaves the train and gets a follower of its own
			expect(y.scan({ { 3, c }, { 4, a, b } })).toBe("")
			expect(y.ids()).toBe("101:1 3:2")
		end)
		it("keeps the train on a grid whose followers were all replaced", function()
			local y = yard()
			y.scan({ { 3, a } })
			local train = y.trains[3]
			expect(y.scan({ { 3, b } })).toBe("")
			expect(y.trains[3] == train).toBe(true)
		end)
	end)

	describe("coupling", function()
		it("merges the other train into the one with the lowest grid", function()
			local y = yard()
			y.scan({ { 3, a }, { 5, b, c } })
			local into = y.trains[3]
			expect(y.scan({ { 3, a, b, c } })).toBe("merged 5 3")
			expect(y.ids()).toBe("3:3")
			expect(y.trains[3] == into).toBe(true)
		end)
		it("joins two trains over a car neither had into the longer one", function()
			local y = yard()
			y.scan({ { 3, a }, { 5, b, c } })
			expect(y.scan({ { 2, a, b, c } })).toBe("merged 3 5")
			expect(y.ids()).toBe("5:3")
		end)
		it("reports a train that is gone", function()
			local y = yard()
			y.scan({ { 3, a }, { 5, d, e } })
			expect(y.scan({ { 5, d, e } })).toBe("gone 3")
			expect(y.scan({ { 5 } })).toBe("gone 5")
			expect(y.ids()).toBe("")
		end)
	end)
end
