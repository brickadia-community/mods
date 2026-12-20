--!nonstrict
-- The signals' wire checks: which mount and side a signal's Mount wire picks, and the
-- error each wiring shows.

local Signals = require("../signals")
local Network = require("../network")

local FRONT, BACK = Network.FRONT, Network.BACK

return function(T)
	local describe, it, expect = T.describe, T.it, T.expect

	local function railMount()
		return { alive = true, type = { name = "BrickComponentType_RailMount" } }
	end

	-- A signal record whose Mount output is wired to each { target, input name } pair.
	local function signal(wires)
		local out = {}
		for _, w in wires do
			table.insert(
				out,
				{ output = { name = "Mount" }, target = w[1], input = { name = w[2] } }
			)
		end
		return { id = 1, c = { alive = true, outputWires = out }, wireErr = "", shown = {} }
	end

	local M = Signals.MESSAGES

	describe("signal wires", function()
		it("takes the Front from Forward Branch and the Back from Backward Branch", function()
			local m = railMount()
			local s = signal({ { m, "forwardBranch" } })
			expect(Signals.resolve(s)).toBe(true)
			expect(s.mount).toBe(m)
			expect(s.side).toBe(FRONT)
			expect(s.wireErr).toBe("")
			s = signal({ { m, "backwardBranch" } })
			Signals.resolve(s)
			expect(s.side).toBe(BACK)
		end)
		it("says so when Mount Branch goes nowhere, or into something else", function()
			local s = signal({})
			Signals.resolve(s)
			expect(s.wireErr).toBe(M.NOT_WIRED)
			s = signal({
				{
					{ alive = true, type = { name = "BrickComponentType_Button" } },
					"forwardBranch",
				},
			})
			Signals.resolve(s)
			expect(s.mount).toBeNil()
			expect(s.wireErr).toBe(M.NOT_WIRED)
		end)
		it("refuses a wire into two sides", function()
			local m = railMount()
			local s = signal({ { m, "forwardBranch" }, { m, "backwardBranch" } })
			Signals.resolve(s)
			expect(s.mount).toBeNil()
			expect(s.wireErr).toBe(M.TWO_SIDES)
		end)
		it("tells when the mount or side changed", function()
			local m = railMount()
			local s = signal({ { m, "forwardBranch" } })
			expect(Signals.resolve(s)).toBe(true)
			expect(Signals.resolve(s)).toBe(false)
		end)
	end)

	describe("signal errors", function()
		local function net(Mrec, s, dup)
			return { mounts = { [s.mount] = Mrec }, sigErr = { [s] = dup } }
		end
		it("shows the wire's error first", function()
			local s = signal({})
			Signals.resolve(s)
			expect(Signals.errorOf(s, nil)).toBe(M.NOT_WIRED)
		end)
		it("shows a mount that doesn't stand upright, and a side with no rails", function()
			local m = railMount()
			local s = signal({ { m, "forwardBranch" } })
			Signals.resolve(s)
			local lying = { upright = false, sides = { { {} }, {} } }
			expect(Signals.errorOf(s, net(lying, s))).toBe(M.NOT_UPRIGHT)
			local bare = { upright = true, sides = { {}, { {} } } }
			expect(Signals.errorOf(s, net(bare, s))).toBe(M.NO_RAILS)
			local good = { upright = true, sides = { { {} }, {} } }
			expect(Signals.errorOf(s, net(good, s))).toBe("")
		end)
		it("shows the build's error for a second signal on one side", function()
			local m = railMount()
			local s = signal({ { m, "forwardBranch" } })
			Signals.resolve(s)
			local good = { upright = true, sides = { { {} }, {} } }
			expect(Signals.errorOf(s, net(good, s, "taken"))).toBe("taken")
		end)
	end)
end
