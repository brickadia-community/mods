--!nonstrict
-- The Regex Limits rule: the limits are its defaults while no host has added it, and follow
-- a changed field while one has.
local limits = require("../rule")

local DEFAULTS = {
	steps = 90000,
	tickSeconds = 0.004,
}

local CHANGED = {
	steps = 1234,
	tickSeconds = 0.0025,
}

return function(T)
	local describe, it, expect = T.describe, T.it, T.expect
	describe("Regex Limits rule", function()
		local ruleType = Content.GameRule.Get("regex:limits")
		it("is defined", function()
			expect(ruleType).never.toBeNil()
		end)
		if not ruleType or GameMode.FindRule(ruleType) then
			T.skip(
				"defaults and changes",
				"remove Regex Limits from the game mode and run them again"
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
				rule.steps = 1234
				rule.gateMs = 2.5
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
