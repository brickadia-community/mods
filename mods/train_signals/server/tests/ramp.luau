--!nonstrict
-- train_signals' speed ramp tests: the curvature under a train, and how the ramp rises, falls
-- back when the train lags behind it, and waits while the rails push the train on.

local Geometry = require("../geometry")
local Control = require("../control")

-- A rail from (ax, ay) heading (dax, day) to (bx, by) heading (dbx, dby), sampled as
-- network.luau samples rails.
local function rail(ax, ay, dax, day, bx, by, dbx, dby)
	local L = {}
	L.px, L.py, L.pz, L.cum, L.len = Geometry.curve(ax, ay, 0, dax, day, bx, by, 0, dbx, dby, 20)
	return L
end

-- The segment of rail L holding the point s units along it.
local function segAt(L, s: number): number
	for i = 1, #L.cum - 1 do
		if L.cum[i + 1] >= s then
			return i
		end
	end
	return #L.cum - 1
end

-- The settings rampUp reads, as settings.luau ships them, with changes.
local function settingsWith(changes)
	local S = {
		rampLagShare = 0.8,
		rampLagSeconds = 2,
		rampLagStuds = 0.75,
		rampMountSeconds = 0.4,
		rampFallMinSpeed = 8,
	}
	for k, v in changes or {} do
		S[k] = v
	end
	return S
end

-- A one-follower train at s units along rail L, its ramp at ramp, and its usual lag usual.
local function trainOn(L, n, s: number, ramp: number, usual: number?)
	local F = { link = L, s = s, seg = segAt(L, s), dir = 1, net = n, scale = 1 }
	return { followers = { F }, ramp = ramp, rampAt = 100, lagUsual = usual }
end

return function(T)
	local describe, it, expect = T.describe, T.it, T.expect

	describe("speed ramp: curvature", function()
		it("is 0 on straight track", function()
			local L = rail(0, 0, 1, 0, 4000, 0, 1, 0)
			expect(Control.curvatureAt(L, segAt(L, 2000))).toBe(0)
		end)
		it("is about one over the radius on a quarter turn", function()
			-- a quarter turn of 80 studs' radius: 1/80 = 0.0125 radians per stud
			local L = rail(0, 0, 1, 0, 800, 800, 0, 1)
			local k = Control.curvatureAt(L, segAt(L, L.len / 2))
			expect(k > 0.0105 and k < 0.0145).toBe(true)
		end)
	end)

	describe("speed ramp: rising", function()
		local n = {}
		local L = rail(0, 0, 1, 0, 8000, 0, 1, 0)
		it("rises at its rate while the train keeps up", function()
			local Tr = trainOn(L, n, 4000, 23, 2.5)
			local r = Control.rampUp(Tr, n, 20, 23, 4, 5, 0.1, settingsWith())
			expect(math.abs(r - 23.4) < 1e-6).toBe(true)
		end)
		it("falls back at its braking rate when the train lags behind it", function()
			local Tr = trainOn(L, n, 4000, 28, 2.5)
			local r = Control.rampUp(Tr, n, 20, 28, 4, 5, 0.1, settingsWith())
			expect(math.abs(r - 27.5) < 1e-6).toBe(true)
		end)
		it("falls back no lower than the train's speed plus its usual lag and a little", function()
			local Tr = trainOn(L, n, 4000, 23.5, 2.5)
			local r = Control.rampUp(Tr, n, 20, 23.5, 4, 5, 0.1, settingsWith())
			expect(math.abs(r - 23.25) < 1e-6).toBe(true)
		end)
		it("keeps rising for a slow train, so it never stalls", function()
			local Tr = trainOn(L, n, 4000, 12, 2.5)
			local r = Control.rampUp(Tr, n, 5, 12, 4, 5, 0.1, settingsWith())
			expect(math.abs(r - 12.4) < 1e-6).toBe(true)
		end)
		it("keeps rising for a train the drag slows", function()
			local Tr = trainOn(L, n, 4000, 28, 2.5)
			Tr.rampVAt, Tr.rampV, Tr.rampDv = 99.8, 21, -3
			local r = Control.rampUp(Tr, n, 20, 28, 4, 5, 0.1, settingsWith())
			expect(math.abs(r - 28.4) < 1e-6).toBe(true)
		end)
		it("keeps rising near a mount, where the rails kick the speed", function()
			local Tr = trainOn(L, n, 50, 28, 2.5)
			local r = Control.rampUp(Tr, n, 20, 28, 4, 5, 0.1, settingsWith())
			expect(math.abs(r - 28.4) < 1e-6).toBe(true)
		end)
		it("waits while the train gains speed faster than its rate", function()
			local Tr = trainOn(L, n, 4000, 23, 2.5)
			Tr.rampVAt, Tr.rampV, Tr.rampDv = 99.8, 19, 6
			local r = Control.rampUp(Tr, n, 20, 23, 4, 5, 0.1, settingsWith())
			expect(r).toBe(23)
		end)
		it("learns the train's usual lag on straight track while rising freely", function()
			local Tr = trainOn(L, n, 4000, 23.5, 2.5)
			Tr.rampFree = true
			Control.rampUp(Tr, n, 20.5, 23.5, 4, 5, 0.5, settingsWith())
			expect(math.abs(Tr.lagUsual - 2.625) < 1e-6).toBe(true)
		end)
		it("leaves the usual lag alone on a curve", function()
			local C = rail(0, 0, 1, 0, 800, 800, 0, 1)
			local Tr = trainOn(C, n, C.len / 2, 23.5, 2.5)
			Tr.rampFree = true
			Control.rampUp(Tr, n, 20.5, 23.5, 4, 5, 0.5, settingsWith())
			expect(Tr.lagUsual).toBe(2.5)
		end)
	end)
end
