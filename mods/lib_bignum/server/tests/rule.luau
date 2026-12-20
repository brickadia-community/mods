--!nonstrict
-- The Big Number Limits rule: the limits are its defaults while no host has added it, and follow
-- a changed field while one has.
local limits = require("../rule")

local DEFAULTS = {
	tickSeconds = 0.008,
	workSeconds = 0.004,
}

local CHANGED = {
	tickSeconds = 0.0025,
	workSeconds = 0.0015,
}

return function(T)
	local describe, it, expect = T.describe, T.it, T.expect
	describe("Big Number Limits rule", function()
		local ruleType = Content.GameRule.Get("lib_bignum:limits")
		it("is defined", function()
			expect(ruleType).never.toBeNil()
		end)
		if not ruleType or GameMode.FindRule(ruleType) then
			T.skip(
				"defaults and changes",
				"remove Big Number Limits from the game mode and run them again"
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
				rule.workMs = 1.5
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
