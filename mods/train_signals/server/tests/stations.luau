--!nonstrict
-- The Stations' and Train Controllers' tests: what a Station reads and the error it shows,
-- the error and Blocked a controller shows for its train, and the order of a chain of
-- controllers.

local Stations = require("../stations")

return function(T)
	local describe, it, expect = T.describe, T.it, T.expect

	local M = Stations.MESSAGES

	describe("Station inputs", function()
		it("reads its name, limit, priority, and Enabled", function()
			local r = { c = { StationName = "Depot", Limit = 2.7, Priority = 300, Enabled = true } }
			Stations.readStation(r)
			expect(r.name).toBe("Depot")
			expect(r.limit).toBe(2)
			expect(r.priority).toBe(255)
			expect(r.enabled).toBe(true)
		end)
		it("reads no limit below 0, and 50 with no priority", function()
			local r = { c = { StationName = 5, Limit = -1, Enabled = false } }
			Stations.readStation(r)
			expect(r.name).toBe("")
			expect(r.limit).toBeNil()
			expect(r.priority).toBe(50)
			expect(r.enabled).toBe(false)
		end)
	end)

	describe("Train Controller rates", function()
		it("keeps Top Speed, Acceleration, and Braking within their fields' limits", function()
			expect(Stations.setRate(500, "TopSpeed")).toBe(200)
			expect(Stations.setRate(80, "Acceleration")).toBe(50)
			expect(Stations.setRate(80, "Braking")).toBe(50)
			expect(Stations.setRate(12.5, "Braking")).toBe(12.5)
		end)
		it("leaves 0, less, and no number to the rule or the followers", function()
			expect(Stations.setRate(0, "Braking")).toBeNil()
			expect(Stations.setRate(-3, "Acceleration")).toBeNil()
			expect(Stations.setRate(nil, "TopSpeed")).toBeNil()
			expect(Stations.setRate(0 / 0, "TopSpeed")).toBeNil()
		end)
		it("keeps a Front Offset of 0 to 200 studs, and leaves less to the cars", function()
			expect(Stations.setFront(0)).toBe(0)
			expect(Stations.setFront(12.5)).toBe(12.5)
			expect(Stations.setFront(900)).toBe(200)
			expect(Stations.setFront(-1)).toBeNil()
			expect(Stations.setFront(nil)).toBeNil()
			expect(Stations.setFront(0 / 0)).toBeNil()
		end)
	end)

	describe("Station errors", function()
		local mount = {}
		local function net(M)
			return { mounts = { [mount] = M } }
		end
		it("asks for a mount, then a name", function()
			expect(Stations.stationError({ mount = nil, name = "Depot" }, nil)).toBe(M.NO_MOUNT)
			expect(Stations.stationError({ mount = mount, name = "" }, nil)).toBe(M.NO_NAME)
		end)
		it("shows a lying mount, and one with no rail at its Back", function()
			local r = { mount = mount, name = "Depot" }
			expect(Stations.stationError(r, net({ upright = false, sides = { {}, { {} } } }))).toBe(
				M.NOT_UPRIGHT
			)
			expect(Stations.stationError(r, net({ upright = true, sides = { { {} }, {} } }))).toBe(
				M.NO_RAILS
			)
			expect(Stations.stationError(r, net({ upright = true, sides = { {}, { {} } } }))).toBe(
				""
			)
		end)
		it("shows nothing before the network is built", function()
			expect(Stations.stationError({ mount = mount, name = "Depot" }, nil)).toBe("")
		end)
	end)

	describe("controller errors", function()
		it("puts the train's own error first", function()
			local e =
				Stations.trainError({ error = "Stopped.", station = "Depot", routeStatus = "none" })
			expect(e).toBe("Stopped.")
		end)
		it("says when no track leads to the Station, or every one is full", function()
			expect(Stations.trainError({ station = "Depot", routeStatus = "none" })).toBe(
				Stations.noTrack("Depot")
			)
			expect(Stations.trainError({ station = "Depot", routeStatus = "full" })).toBe(
				Stations.allFull("Depot")
			)
		end)
		it("shows the last Branch Up or Branch Down error, else nothing", function()
			expect(Stations.trainError({ stepError = "No junction is ahead of the train." })).toBe(
				"No junction is ahead of the train."
			)
			expect(Stations.trainError({ station = "Depot", routeStatus = "found" })).toBe("")
		end)
	end)

	describe("Blocked", function()
		local function blocked(T): boolean
			return Stations.blockedOf(T)
		end
		local function at(kind: string, speed: number, managed: boolean?)
			return { managed = managed ~= false, speed = speed, limit = { kind = kind } }
		end
		it("is on for a managed train standing at a signal or behind a train", function()
			for _, kind in { "block", "red", "train", "against" } do
				expect(blocked(at(kind, 0))).toBe(true)
			end
		end)
		it("is off for a moving train, one at its Station, and one not managed", function()
			expect(blocked(at("red", 5))).toBe(false)
			expect(blocked(at("stop", 0))).toBe(false)
			expect(blocked(at("red", 0, false))).toBe(false)
		end)
		it("is off for a parked train, and on for one told to go on while it waits", function()
			local p = { station = "Depot" }
			expect(blocked({ managed = true, speed = 0, parked = p, station = "Depot" })).toBe(
				false
			)
			expect(blocked({ managed = true, parked = p, station = "Yard" })).toBe(true)
		end)
	end)

	describe("Waiting For", function()
		-- a train standing at a limit point of this kind, with fields
		local function at(kind: string, fields)
			local T = { managed = true, speed = 0, station = "Depot", limit = { kind = kind } }
			for k, v in fields or {} do
				T[k] = v
			end
			return T
		end
		local other = { id = 7, name = "ExampleTrain" }
		local W = Stations.WAITS
		local cases = {
			{
				"names the train in the way",
				at("block", { waitWhat = "train", waitTrain = other }),
				"ExampleTrain",
			},
			{
				"gives a train with no Name its number",
				at("block", { waitWhat = "train", waitTrain = { id = 7 } }),
				"train 7",
			},
			{
				"names the train ahead in its own block",
				at("train", { limit = { kind = "train", train = other } }),
				"ExampleTrain",
			},
			{ "tells of Force Red at the signal", at("red"), W.FORCE_RED },
			{
				"tells of Force Red further along a chain",
				at("block", { waitWhat = "red" }),
				W.FORCE_RED,
			},
			{ "tells of a signal that faces the other way", at("against"), W.FACING_AWAY },
			{
				"names the Station with no room",
				at("block", { waitWhat = "full" }),
				"room at Depot",
			},
			{
				"says so while it looks for a way",
				at("block", { waitWhat = "route" }),
				"a way to Depot",
			},
			{ "is empty when nothing holds the train up", at("block"), "" },
			{ "is empty for a moving train", at("red", { speed = 5 }), "" },
			{
				"is empty when Error says why the train stopped",
				at("red", { error = "Stopped." }),
				"",
			},
		}
		for _, case in cases do
			it(case[1], function()
				expect(Stations.waitingFor(case[2])).toBe(case[3])
			end)
		end
		it("follows a parked train told to go on", function()
			local T = { managed = true, parked = { station = "Depot" }, station = "Yard" }
			T.routeStatus = "full"
			expect(Stations.waitingFor(T)).toBe("room at Yard")
			T.routeStatus = "pending"
			expect(Stations.waitingFor(T)).toBe("a way to Yard")
			T.routeStatus, T.waitWhat, T.waitTrain = "found", "train", other
			expect(Stations.waitingFor(T)).toBe("ExampleTrain")
			T.station = "Depot"
			expect(Stations.waitingFor(T)).toBe("")
		end)
	end)

	describe("controller chains", function()
		it("runs from the front along Next Car wires", function()
			local a, b, c = {}, {}, {}
			local ra, rb, rc = { nexts = { b } }, { nexts = { c } }, { nexts = {} }
			local chain = Stations.chainFrom(ra, { [a] = ra, [b] = rb, [c] = rc })
			expect(#chain).toBe(3)
			expect(chain[1]).toBe(ra)
			expect(chain[3]).toBe(rc)
		end)
		it("ends at a loop", function()
			local a, b = {}, {}
			local ra, rb = { nexts = { b } }, { nexts = { a } }
			expect(#Stations.chainFrom(ra, { [a] = ra, [b] = rb })).toBe(2)
		end)
	end)

	describe("controller texts", function()
		it("cut a long Station name", function()
			local long = string.rep("x", 300)
			expect(#Stations.noTrack(long) < 120).toBe(true)
		end)
	end)
end
