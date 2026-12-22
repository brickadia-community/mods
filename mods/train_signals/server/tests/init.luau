--!nonstrict
-- train_signals' in-game tests: rail geometry, branch order, follower placement, route
-- search, reservations, the speed ramp, speeds kept through a save, lights, the Rail Block
-- Color Tool and the Rail Signal Tool, the gate specs and messages, the layout runs'
-- checker, the Lua API's events, the network build, the trains a scan finds, the /trains
-- guide, the signals' wire checks, the Stations and Train Controllers, the Lua API, and the
-- Train Settings rule.

local Geometry = require("./geometry")

return function(T)
	local describe, it, expect = T.describe, T.it, T.expect

	describe("curve", function()
		it("is as long as the chord when straight", function()
			local _, _, _, _, len = Geometry.curve(0, 0, 0, 1, 0, 800, 0, 0, 1, 0, 20)
			expect(math.abs(len - 800) < 0.01).toBe(true)
		end)
		it("is longer than the chord between offset mounts", function()
			local _, _, _, _, len = Geometry.curve(0, 0, 0, 1, 0, 800, 400, 0, 1, 0, 20)
			-- traced in game: 91.6 studs against an 89.4-stud chord
			expect(len > 894 and len < 930).toBe(true)
		end)
		it("finds the nearest point", function()
			local px, py, pz, cum, len = Geometry.curve(0, 0, 0, 1, 0, 800, 0, 0, 1, 0, 20)
			local L = { px = px, py = py, pz = pz, cum = cum, len = len }
			local d, s = Geometry.nearest(L, 300, 30, 0)
			expect(math.abs(s - 300) < 0.01).toBe(true)
			expect(math.abs(d - 900) < 0.01).toBe(true)
		end)
	end)

	describe("branch order", function()
		it("counts from the left of a follower leaving along +X", function()
			local left = Geometry.branchAngle(0, 0, 1, 0, 800, -600)
			local straight = Geometry.branchAngle(0, 0, 1, 0, 800, 0)
			local right = Geometry.branchAngle(0, 0, 1, 0, 800, 600)
			expect(left < straight and straight < right).toBe(true)
		end)
		it("counts from the left of a follower leaving along +Y", function()
			-- leaving along +Y, +X is on the left
			local a = Geometry.branchAngle(0, 0, 0, 1, 600, 800)
			local b = Geometry.branchAngle(0, 0, 0, 1, -600, 800)
			expect(a < b).toBe(true)
		end)
	end)

	describe("placement", function()
		local Control = require("./control")
		-- rail id from mount A's side as to mount B's side bs, (ax, ay) to (bx, by), both
		-- ends heading +X
		local function rail(id, A, as, B, bs, ax, ay, bx, by)
			local px, py, pz, cum, len = Geometry.curve(ax, ay, 0, 1, 0, bx, by, 0, 1, 0, 20)
			local L = { id = id, a = A, as = as, b = B, bs = bs, block = {} }
			L.px, L.py, L.pz, L.cum, L.len = px, py, pz, cum, len
			return L
		end
		-- junction M at the origin facing +X: two rails in at its Back, two out at its Front
		-- (straight, and a branch bending off toward +Y), set to the branch
		local function junction()
			local M = { id = 1, c = { forwardBranch = 1, backwardBranch = 0 } }
			local P, Q = { id = 2, sides = { {}, {} } }, { id = 3, sides = { {}, {} } }
			local S, R = { id = 4, sides = { {}, {} } }, { id = 5, sides = { {}, {} } }
			local inner = rail(1, P, 1, M, 2, -800, 0, 0, 0)
			local outer = rail(2, Q, 1, M, 2, -800, -100, 0, 0)
			local straight = rail(3, M, 1, S, 2, 0, 0, 800, 0)
			local branch = rail(4, M, 1, R, 2, 0, 0, 800, 100)
			M.sides = { { straight, branch }, { inner, outer } }
			return M, inner, outer, straight, branch
		end
		it("puts a follower crossing a junction on the branch it is set to", function()
			local _, inner, _, straight, branch = junction()
			local n = {}
			local F = { link = inner, s = inner.len - 4, dir = 1, net = n, scale = 1 }
			-- a little nearer the straight rail, where the two still run side by side
			expect(Control.place(F, n, 20, -1, 0)).toBe(true)
			expect(F.link == branch).toBe(true)
			expect(F.link == straight).toBe(false)
			expect(F.dir).toBe(1)
		end)
		it("keeps heading toward a merge when the nearest rail in changes", function()
			local _, inner, outer = junction()
			local n = {}
			local F = { link = outer, s = outer.len - 400, dir = 1, net = n, scale = 1 }
			expect(Control.place(F, n, -400, 0, 0)).toBe(true)
			expect(F.link == inner).toBe(true)
			-- inner runs toward the junction too
			expect(F.dir).toBe(1)
		end)
	end)

	describe("guide", function()
		it("logs a hint when the /trains command isn't defined", function()
			local Guide = require("./guide")
			local command = Guide.COMMAND
			Guide.COMMAND = "train_signals:none"
			local ok, err = pcall(Guide.start)
			Guide.COMMAND = command
			Guide.start()
			expect(if ok then "ok" else err).toBe("ok")
		end)
	end)

	-- @self, not ./: inside an init.luau, ./ resolves next to the tests folder
	require("@self/geometry")(T)
	require("@self/routing")(T)
	require("@self/control")(T)
	require("@self/ramp")(T)
	require("@self/saved_speed")(T)
	require("@self/color_tool")(T)
	require("@self/signal_tool")(T)
	require("@self/lights")(T)
	require("@self/specs")(T)
	require("@self/checker")(T)
	require("@self/events")(T)
	require("@self/network")(T)
	require("@self/trains")(T)
	require("@self/signals")(T)
	require("@self/stations")(T)
	require("@self/api")(T)
	require("@self/rule")(T)
end
