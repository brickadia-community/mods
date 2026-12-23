--!nonstrict
-- Checks for the ticker's every option: when a call counts as late, and calls over time.
local Handle = require("../handle")
local Helpers = require("../helpers")
local Test = require("../test")

return function(T)
	local describe, it, expect = T.describe, T.it, T.expect

	-- a ticker whose last call was since seconds and ticks ticks ago
	local function lateBy(options, since: number, ticks: number?): boolean
		if ticks then
			options.frame = function()
				return 1000 + ticks
			end
		end
		local ticker = Helpers.ticker(function() end, options)
		local raw = Handle.unwrap(ticker)
		raw.last, raw.lastFrame = os.clock() - since, if ticks then 1000 else nil
		return ticker:isStale()
	end

	describe("ticker every", function()
		-- options, seconds since the last call, ticks since then, and whether it is stale
		local cases = {
			{ "every tick, on time", {}, 0.1, nil, false },
			{ "every tick, late", {}, 0.5, nil, true },
			{ "waiting for its next call", { every = 1 }, 0.9, nil, false },
			{ "a little late", { every = 1 }, 1.1, nil, false },
			{ "late", { every = 1 }, 1.5, nil, true },
			{ "late by its own stale", { every = 1, stale = 1 }, 1.5, nil, false },
			{ "later than its own stale", { every = 1, stale = 0.1 }, 1.5, nil, true },
			{ "late by many short ticks", { every = 1 }, 1.5, 90, true },
			{ "due on a long tick", { every = 1 }, 1.4, 2, false },
			{ "every tick, one long tick", {}, 1, 1, false },
			{ "every tick, three missed", {}, 1, 3, true },
		}
		for _, case in cases do
			it(case[1], function()
				expect(lateBy(case[2], case[3], case[4])).toBe(case[5])
			end)
		end
	end)

	T.spawn(function()
		local calls, errors = 0, 0
		local ticker = Helpers.ticker(function()
			calls += 1
			error("a call that fails", 0)
		end, {
			every = 0.2,
			onError = function()
				errors += 1
			end,
		})
		ticker:start()
		task.wait(1.1)
		ticker:stop()
		local at = calls
		-- a server under load may skip some
		T.check("ticker every: calls over a second", at >= 2 and at <= 7, Test.show(at))
		T.check("ticker every: goes on after an error", errors == at)
		task.wait(0.5)
		T.check("ticker every: stop ends it", calls == at)
	end)
end
