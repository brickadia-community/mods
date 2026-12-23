--!nonstrict
-- Checks for Helpers.hooks, with stand-in subscriptions and with a hook of the game's own.
local Helpers = require("../helpers")

-- a stand-in subscription; with refusal, Disconnect raises it
local function stand(refusal: string?)
	local sub = { alive = true, calls = 0, refusal = refusal }
	function sub:Disconnect()
		self.calls += 1
		if self.refusal then
			error(self.refusal, 0)
		end
		self.alive = false
	end
	return sub
end

return function(T)
	local describe, it, expect = T.describe, T.it, T.expect

	describe("hooks", function()
		it("own returns the subscription", function()
			local hooks, sub = Helpers.hooks(), stand()
			expect(hooks:own(sub)).toBe(sub)
			expect(hooks:own(nil)).toBeNil()
		end)
		it("disconnect disconnects each hook once", function()
			local hooks, a, b = Helpers.hooks(), stand(), stand()
			hooks:own(a)
			hooks:own(b)
			hooks:disconnect()
			hooks:disconnect()
			expect(a.calls).toBe(1)
			expect(b.calls).toBe(1)
		end)
		it("a list can be filled again", function()
			local hooks, a, b = Helpers.hooks(), stand(), stand()
			hooks:own(a)
			hooks:disconnect()
			hooks:own(b)
			expect(b.alive).toBe(true)
			hooks:disconnect()
			expect(b.alive).toBe(false)
		end)
		it("leaves a hook alone that a reload disconnected", function()
			local hooks, gone = Helpers.hooks(), stand("gone")
			gone.alive = false
			hooks:own(gone)
			hooks:disconnect()
			expect(gone.calls).toBe(0)
		end)
		it("keeps a hook the game refuses to disconnect, and raises why", function()
			local hooks, a, b, c = Helpers.hooks(), stand(), stand("refused"), stand()
			hooks:own(a)
			hooks:own(b)
			hooks:own(c)
			expect(function()
				hooks:disconnect()
			end).toThrow("refused")
			expect(a.alive or c.alive).toBe(false)
			b.refusal = nil
			hooks:disconnect()
			expect(b.alive).toBe(false)
			expect(a.calls + c.calls).toBe(2)
		end)
		it("works with the game's hooks", function()
			local hooks = Helpers.hooks()
			local sub = hooks:own(Player.Left:Observe(function() end))
			expect(sub.alive).toBe(true)
			hooks:disconnect()
			expect(sub.alive).toBe(false)
			-- one that is disconnected already
			local again = hooks:own(Player.Left:Observe(function() end))
			again:Disconnect()
			hooks:disconnect()
			expect(again.alive).toBe(false)
		end)
		it("two lists are apart", function()
			local one, two, a = Helpers.hooks(), Helpers.hooks(), stand()
			one:own(a)
			two:disconnect()
			expect(a.alive).toBe(true)
		end)
	end)
end
