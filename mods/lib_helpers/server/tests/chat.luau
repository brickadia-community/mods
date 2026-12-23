--!nonstrict
-- Checks for Helpers.escapeMarkup, and for Helpers.messageAll's sending with stand-in
-- players, so that a run writes nothing in chat.
local Chat = require("../chat")
local Helpers = require("../helpers")

return function(T)
	local describe, it, expect = T.describe, T.it, T.expect

	describe("escapeMarkup", function()
		local cases = {
			{ "plain text", "ExamplePlayer", "ExamplePlayer" },
			{ "empty text", "", "" },
			{ "a tag", "<b>hi</>", "&lt;b&gt;hi&lt;/&gt;" },
			{ "underscores", "_a_b", "&und;a&und;b" },
			{
				"other characters",
				'naïve & 50% :brick: "q" \\ ;',
				'naïve & 50% :brick: "q" \\ ;',
			},
			{ "escaped text", "&lt;b&gt;&und;", "&lt;b&gt;&und;" },
		}
		for _, case in cases do
			it(case[1], function()
				expect(Helpers.escapeMarkup(case[2])).toBe(case[3])
			end)
		end
		it("gives one value", function()
			expect(select("#", Helpers.escapeMarkup("<"))).toBe(1)
		end)
	end)

	describe("messageAll", function()
		-- a stand-in player; with failure, Message raises it
		local function player(failure: string?, gone: boolean?)
			local p = { alive = not gone, got = {} }
			function p:Message(text)
				if failure then
					error(failure, 0)
				end
				table.insert(self.got, text)
			end
			return p
		end
		it("sends the text, markup and all, to each player", function()
			local a, b = player(), player()
			Chat.sendTo({ a, b }, "<b>hi</>")
			expect(a.got).toEqual({ "<b>hi</>" })
			expect(b.got).toEqual({ "<b>hi</>" })
		end)
		it("passes over a player who is gone", function()
			local a = player()
			Chat.sendTo({ player("destroyed", true), a }, "hi")
			expect(a.got).toEqual({ "hi" })
		end)
		it("raises any other error once everyone had the text", function()
			local a = player()
			expect(function()
				Chat.sendTo({ player("refused"), a }, "hi")
			end).toThrow("refused")
			expect(a.got).toEqual({ "hi" })
		end)
	end)
end
