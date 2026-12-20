--!nonstrict
-- A train saved while the mod slows it: the head Train Controller's OwnSpeeds keeps each
-- follower's own speed, and the followers get it back after a load. Components, grids,
-- and controllers here are plain tables standing in for the game's.

local Speed = require("../speed")
local Stations = require("../stations")

-- a grid whose places are its own, moved by (dx, 0, 0) in the world
local function grid(dx: number)
	return {
		ToWorld = function(_, p)
			return Vector3(p.x + dx, p.y, p.z)
		end,
		ToLocal = function(_, p)
			return Vector3(p.x - dx, p.y, p.z)
		end,
	}
end

-- a train of motor followers on cars 0, 500, 1000, ... units along, each at speed
local function train(speeds: { number }, canDecrease: boolean?)
	local T = { followers = {} }
	for i, v in speeds do
		local c = { speed = v, canDecreaseSpeed = if canDecrease == nil then true else canDecrease }
		table.insert(T.followers, {
			c = c,
			kind = "motor",
			grid = grid((i - 1) * 500),
			localPos = Vector3(0, 0, 20),
			scale = 1,
		})
	end
	return T
end

local function controller(text: string?)
	return { c = { OwnSpeeds = text or "" }, grid = grid(0), shown = {} }
end

-- saves train T, slowed to cap, through its head controller, and loads it again as a train
-- of the same cars whose followers hold the lowered speeds: returns the loaded train
local function saveAndLoad(T, cap: number, order: { number }?)
	for _, F in T.followers do
		Speed.limitFollower(F, cap)
	end
	local head = controller()
	Stations.keepOwnSpeeds(T, head, { head }, nil, os.clock())
	local saved = head.c.OwnSpeeds
	local loaded = { followers = {} }
	for i in T.followers do
		local F = T.followers[if order then order[i] else i]
		local c = { speed = F.c.speed, canDecreaseSpeed = F.c.canDecreaseSpeed }
		table.insert(loaded.followers, {
			c = c,
			kind = F.kind,
			grid = F.grid,
			localPos = F.localPos,
			scale = 1,
		})
	end
	local h2 = controller(saved)
	Stations.keepOwnSpeeds(loaded, h2, { h2 }, nil, os.clock())
	return loaded, saved, h2
end

return function(T)
	local describe, it, expect = T.describe, T.it, T.expect

	describe("saved own speeds", function()
		it("are kept by the head controller only while the mod slows a follower", function()
			local tr = train({ 60, 60 })
			local head = controller()
			Stations.keepOwnSpeeds(tr, head, { head }, nil, os.clock())
			expect(head.c.OwnSpeeds).toBe("")
			Speed.limitFollower(tr.followers[1], 20)
			Speed.limitFollower(tr.followers[2], 20)
			Stations.keepOwnSpeeds(tr, head, { head }, nil, os.clock())
			expect(#Speed.parseOwn(head.c.OwnSpeeds)).toBe(2)
			Speed.limitFollower(tr.followers[1], Speed.HUGE)
			Speed.limitFollower(tr.followers[2], Speed.HUGE)
			Stations.keepOwnSpeeds(tr, head, { head }, nil, os.clock())
			expect(head.c.OwnSpeeds).toBe("")
		end)

		it("come back after a load, so a train saved while slowed doesn't crawl", function()
			local loaded = saveAndLoad(train({ 60, 45 }), 20)
			local a, b = loaded.followers[1], loaded.followers[2]
			expect(a.c.speed).toBe(20)
			Speed.limitFollower(a, Speed.HUGE)
			Speed.limitFollower(b, Speed.HUGE)
			expect(a.c.speed).toBe(60)
			expect(b.c.speed).toBe(45)
		end)

		it("keep a follower's own speed while it is still slowed after the load", function()
			local loaded = saveAndLoad(train({ 60 }), 20)
			local F = loaded.followers[1]
			Speed.limitFollower(F, 30)
			expect(F.c.speed).toBe(30)
			expect(Speed.topOf(loaded, 0, 1)).toBe(60)
		end)

		it("go to the follower that sat in the same place on the train", function()
			-- the loaded train lists its followers the other way round
			local loaded = saveAndLoad(train({ 60, 45 }), 20, { 2, 1 })
			for _, F in loaded.followers do
				Speed.limitFollower(F, Speed.HUGE)
			end
			expect(loaded.followers[1].c.speed).toBe(45)
			expect(loaded.followers[2].c.speed).toBe(60)
		end)

		it("bring back a follower's Can Decrease Speed off", function()
			local loaded = saveAndLoad(train({ 60 }, false), 20)
			local F = loaded.followers[1]
			expect(F.c.canDecreaseSpeed).toBe(true)
			Speed.limitFollower(F, Speed.HUGE)
			expect(F.c.speed).toBe(60)
			expect(F.c.canDecreaseSpeed).toBe(false)
		end)

		it("keep a reversing follower's direction", function()
			local loaded = saveAndLoad(train({ -50 }), 10)
			local F = loaded.followers[1]
			expect(F.c.speed).toBe(-10)
			Speed.limitFollower(F, Speed.HUGE)
			expect(F.c.speed).toBe(-50)
		end)

		it("keep an entry no follower took for a car that joins later", function()
			local tr = train({ 60, 60 })
			local _, saved = saveAndLoad(tr, 20)
			-- only the first car is on the train at first
			local first = train({ 20 })
			local h = controller(saved)
			Stations.keepOwnSpeeds(first, h, { h }, nil, os.clock())
			expect(#Speed.parseOwn(h.c.OwnSpeeds)).toBe(2)
			Speed.limitFollower(first.followers[1], Speed.HUGE)
			expect(first.followers[1].c.speed).toBe(60)
		end)

		it("leave out entries that don't parse", function()
			local list =
				Speed.parseOwn("m,0,0,20,0,0,0,60,0;x,1,2;m,0,0,a,0,0,0,60,0;r,1,2,3,4,5,6,-7.5,1")
			expect(#list).toBe(2)
			expect(list[2].top).toBe(-7.5)
			expect(list[2].brakingOff).toBe(true)
		end)
	end)
end
