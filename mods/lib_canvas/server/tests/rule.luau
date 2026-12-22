--!nonstrict
-- The Canvas Limits rule: the limits are its defaults while no host has added it, and follow
-- a changed field while one has.
local limits = require("../rule")

local DEFAULTS = {
	gateSeconds = 0.004,
	commandSeconds = 0.004,
	meshSeconds = 0.002,
	brickChanges = 1000,
	textBytes = 65536,
}

local CHANGED = {
	gateSeconds = 0.0025,
	commandSeconds = 0.0015,
	meshSeconds = 0.0005,
	brickChanges = 200,
	textBytes = 8192,
}

return function(T)
	local describe, it, expect = T.describe, T.it, T.expect
	describe("Canvas Limits rule", function()
		local ruleType = Content.GameRule.Get("lib_canvas:limits")
		it("is defined", function()
			expect(ruleType).never.toBeNil()
		end)
		if not ruleType or GameMode.FindRule(ruleType) then
			T.skip(
				"defaults and changes",
				"remove Canvas Limits from the game mode and run them again"
			)
			return
		end
		it("gives the defaults while the rule isn't added", function()
			expect(limits(true)).toEqual(DEFAULTS)
		end)
		it("follows the rule's fields while it is added", function()
			local rule = GameMode.AddRule(ruleType)
			local ok, got = pcall(function()
				local added = limits(true)
				rule.gateMs = 2.5
				rule.commandMs = 1.5
				rule.meshMs = 0.5
				rule.brickChanges = 200
				rule.textBytes = 8192
				return { added = added, changed = limits(true) }
			end)
			if rule then
				GameMode.RemoveRule(rule)
			end
			local after = limits(true)
			expect(rule).never.toBeNil()
			expect(ok).toBe(true)
			expect(got.added).toEqual(DEFAULTS)
			expect(got.changed).toEqual(CHANGED)
			expect(after).toEqual(DEFAULTS)
		end)
	end)
end
