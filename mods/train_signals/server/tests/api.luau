--!nonstrict
-- The Lua API's tests: sides, junctions, and Trains.setBranch on a stand-in network, and
-- how Trains.setStops reads its entries.

local Api = require("../api")
local Network = require("../network")
local Control = require("../control")
local Geometry = require("../geometry")

local FRONT, BACK = Network.FRONT, Network.BACK

-- A junction: mount J's Front leads to two mounts, with a signal on J's Front when override.
local function junction(override: boolean?)
	local n = { mounts = {}, mountList = {}, links = {}, blocks = {} }
	local function mount(x, y)
		local M = {
			id = #n.mountList + 1,
			c = { forwardBranch = 0, backwardBranch = 0 },
			x = x,
			y = y,
			z = 0,
			fx = 1,
			fy = 0,
			sides = { {}, {} },
			sig = {},
		}
		table.insert(n.mountList, M)
		n.mounts[M.c] = M
		return M
	end
	local J, A, B = mount(0, 0), mount(400, -300), mount(400, 300)
	for _, O in { A, B } do
		local L = { id = #n.links + 1, a = J, as = FRONT, b = O, bs = BACK }
		L.px, L.py, L.pz, L.cum, L.len = Geometry.curve(0, 0, 0, 1, 0, O.x, O.y, 0, 1, 0, 20)
		L.block = { id = 1 }
		table.insert(n.links, L)
		table.insert(J.sides[FRONT], L)
		table.insert(O.sides[BACK], L)
	end
	if override then
		J.sig[FRONT] = { branch = 1 }
	end
	return n, J
end

return function(T)
	local describe, it, expect = T.describe, T.it, T.expect

	local function isolated(fn)
		local snap = Control.snapshot()
		Control.restore({ holders = {}, locks = {}, list = {}, wants = {} })
		local ok, err = pcall(fn)
		Control.restore(snap)
		if not ok then
			error(err, 0)
		end
	end

	describe("Lua API: junctions", function()
		it("tells a junction's branch and branches, by side name or number", function()
			local n, J = junction()
			Network.withNetwork(n, function()
				local j = Api.junction(J.c, "Front")
				expect(j.branch).toBe(0)
				expect(j.branches).toBe(2)
				expect(j.heldBy).toBeNil()
				expect(Api.junction(J.c, "back").branches).toBe(0)
				expect(Api.junction(J.c, 1).branches).toBe(2)
			end)
		end)
		it("raises for a side that is neither Front nor Back", function()
			local _, J = junction()
			expect(function()
				Api.junction(J.c, "Up")
			end).toThrow()
		end)
		it("sets a branch, clamped to the junction's", function()
			isolated(function()
				local n, J = junction()
				Network.withNetwork(n, function()
					expect((Api.setBranch(J.c, "Front", 1))).toBe(true)
					expect(J.c.forwardBranch).toBe(1)
					expect((Api.setBranch(J.c, "Front", 5))).toBe(true)
					expect(J.c.forwardBranch).toBe(1)
					expect(Api.junction(J.c, "Front").branch).toBe(1)
				end)
			end)
		end)
		it("refuses a component that isn't a rail mount", function()
			isolated(function()
				local n = junction()
				Network.withNetwork(n, function()
					local c = { type = { name = "BrickComponentType_WireGraph_Exec_Not" } }
					local ok, why = Api.setBranch(c, "Front", 1)
					expect(ok).toBe(false)
					expect(why).toBe(Control.MESSAGES.NOT_A_MOUNT)
				end)
			end)
		end)
		it("clamps a branch on a mount the network doesn't have yet", function()
			isolated(function()
				local n = junction()
				Network.withNetwork(n, function()
					local other = { type = { name = "BrickComponentType_RailMount" } }
					local c = {
						type = { name = "BrickComponentType_RailMount" },
						forwardBranch = 0,
						backwardBranch = 0,
						inputWires = {},
					}
					-- two rails from its Front, the second listed twice
					c.outputWires = {
						{ output = { name = "front" }, target = other, input = { name = "back" } },
						{
							output = { name = "front" },
							target = n.mountList[2].c,
							input = { name = "back" },
						},
						{
							output = { name = "front" },
							target = n.mountList[2].c,
							input = { name = "back" },
						},
					}
					expect((Api.setBranch(c, "Front", 5))).toBe(true)
					expect(c.forwardBranch).toBe(1)
					expect((Api.setBranch(c, "Back", 3))).toBe(true)
					expect(c.backwardBranch).toBe(0)
					expect((Api.setBranch(c, "Front", -2))).toBe(true)
					expect(c.forwardBranch).toBe(0)
				end)
			end)
		end)
		it("refuses a junction whose signal has Branch Override set", function()
			isolated(function()
				local n, J = junction(true)
				Network.withNetwork(n, function()
					local ok, why = Api.setBranch(J.c, "Front", 0)
					expect(ok).toBe(false)
					expect(why).toBe(Control.MESSAGES.STEP_OVERRIDE)
				end)
			end)
		end)
	end)

	describe("Lua API: setStops", function()
		it("leaves out entries with no name or no mount, and counts them", function()
			local m = {}
			local skipped = Api.setStops({
				{ name = "Depot", mount = m },
				{ name = "", mount = m },
				{ mount = m },
				{ name = "Yard" },
				"not a table",
			})
			Api.setStops({})
			expect(skipped).toBe(4)
		end)
		it("raises an error for two Stations with one id", function()
			local m = {}
			expect(function()
				Api.setStops({
					{ id = "a", name = "A", mount = m },
					{ id = "a", name = "B", mount = m },
				})
			end).toThrow()
			expect(function()
				-- the second entry's default id is its place in the list, 2
				Api.setStops({ { id = 2, name = "A", mount = m }, { name = "B", mount = m } })
			end).toThrow()
			Api.setStops({})
		end)
		it("sends the Stations again only when one comes, goes, or moves", function()
			local real = Control.router
			local stub = { sets = 0, opens = 0 }
			function stub.setStops(self)
				self.sets += 1
			end
			function stub.stopsChanged(self)
				self.opens += 1
			end
			function stub.reserved()
				return 0
			end
			Control.router = stub
			local ok, err = pcall(function()
				local m1, m2 = {}, {}
				local function stops(limit, enabled, nameB, mountB)
					return {
						{ id = "a", name = "A", mount = m1, limit = limit, enabled = enabled },
						{ id = "b", name = nameB or "B", mount = mountB or m2 },
					}
				end
				Api.setStops(stops(1, true))
				local sets = stub.sets
				expect(sets).toBe(1)
				-- the same Stations, as a script calling it every tick gives them
				Api.setStops(stops(1, true))
				expect(stub.sets).toBe(sets)
				expect(stub.opens).toBe(0)
				-- a higher limit changes in place, and opens the Station
				Api.setStops(stops(2, true))
				expect(stub.sets).toBe(sets)
				expect(stub.opens).toBe(1)
				-- a lower limit and closing it open nothing; enabling it again does
				Api.setStops(stops(1, false))
				expect(stub.opens).toBe(1)
				Api.setStops(stops(1, true))
				expect(stub.sets).toBe(sets)
				expect(stub.opens).toBe(2)
				-- the same Stations in another order
				local list = stops(1, true)
				Api.setStops({ list[2], list[1] })
				expect(stub.sets).toBe(sets)
				-- a new name, a new mount, a new side, and one Station fewer each send them
				Api.setStops(stops(1, true, "C"))
				expect(stub.sets).toBe(sets + 1)
				Api.setStops(stops(1, true, "C", m1))
				expect(stub.sets).toBe(sets + 2)
				local sided = stops(1, true, "C", m1)
				sided[2].side = "Front"
				Api.setStops(sided)
				expect(stub.sets).toBe(sets + 3)
				Api.setStops({ sided[1] })
				expect(stub.sets).toBe(sets + 4)
				Api.setStops({})
			end)
			Control.router = real
			if not ok then
				error(err, 0)
			end
		end)
	end)
end
