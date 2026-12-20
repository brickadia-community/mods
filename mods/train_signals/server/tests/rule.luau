--!nonstrict
-- The Train Settings rule: rail coloring, acceleration, and braking are its defaults while no
-- host has added it, and follow a changed field while one has, in trains' stopping room too.
local readRule = require("../rule")
local Control = require("../control")

local DEFAULTS = {
	colorRails = false,
	acceleration = 4,
	braking = 5,
}

local CHANGED = {
	colorRails = true,
	acceleration = 6,
	braking = 8,
}

-- the room a full-size train at 10 studs per second with no Braking of its own needs to stop
-- at twice the rule's braking rate, in units: 10 * 10 / (4 * braking) studs
local function room(): number
	return Control.stopRoomOf({ speed = 10, followers = { { scale = 1 } } })
end

return function(T)
	local describe, it, expect = T.describe, T.it, T.expect
	describe("Train Settings rule", function()
		local ruleType = Content.GameRule.Get("train_signals:settings")
		it("is defined", function()
			expect(ruleType).never.toBeNil()
		end)
		if not ruleType or GameMode.FindRule(ruleType) then
			T.skip(
				"defaults and changes",
				"remove Train Settings from the game mode and run them again"
			)
			return
		end
		it("gives the defaults while the rule isn't added", function()
			expect(readRule(true)).toEqual(DEFAULTS)
			Control.readRule(true)
			expect(room()).toBeCloseTo(50, 3)
		end)
		it("follows the rule's fields while it is added", function()
			local rule = GameMode.AddRule(ruleType)
			local ok, got = pcall(function()
				local added = readRule(true)
				rule.colorRails = true
				rule.acceleration = 6
				rule.braking = 8
				local changed = readRule(true)
				Control.readRule(true)
				return { added = added, changed = changed, room = room() }
			end)
			if rule then
				GameMode.RemoveRule(rule)
			end
			local after = readRule(true)
			Control.readRule(true)
			local roomAfter = room()
			expect(rule).never.toBeNil()
			expect(ok).toBe(true)
			expect(got.added).toEqual(DEFAULTS)
			expect(got.changed).toEqual(CHANGED)
			expect(got.room).toBeCloseTo(31.25, 3)
			expect(after).toEqual(DEFAULTS)
			expect(roomAfter).toBeCloseTo(50, 3)
		end)
	end)
end
