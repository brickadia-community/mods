--!nonstrict
-- The signals' light outputs: exactly one of Green, Yellow, Red (and Blue on a Chain
-- Signal) is on, and it matches Color, in every state the signal can show. Icon shows the
-- same state.

local Signals = require("../signals")

return function(T)
	local describe, it, expect = T.describe, T.it, T.expect

	-- A signal record on a stand-in component, and a network that gives it block B.
	local function signal(chain: boolean)
		local c = { alive = true }
		local s = { id = 0, c = c, chain = chain, wireErr = "", shown = {} }
		local B = {}
		local net = { signals = { [c] = s }, sigBlock = { [s] = B }, sigErr = {}, mounts = {} }
		return s, net, B
	end

	-- Which lights are on, as "Green", "Red", ..., and whether Color matches the one on.
	local function lights(s)
		local on, names = {}, { "Green", "Yellow", "Red" }
		if s.chain then
			table.insert(names, "Blue")
		end
		for _, name in names do
			if s.c[name] == true then
				table.insert(on, name)
			end
		end
		local matches = #on == 1 and s.c.Color == Signals.COLORS[on[1]]
		return table.concat(on, ","), matches
	end

	local function run(chain: boolean, state)
		local s, net, B = signal(chain)
		s.forceRed = state.forceRed
		s.wireErr = state.err or ""
		s.kind = if state.kind then "train_signals:test_kind" else nil
		local remove = Signals.addKind("train_signals:test_kind", state.kind)
		local saved = Signals.control
		Signals.control = {
			chainExits = function()
				return state.total or 1, state.free or 1
			end,
			approachOf = function()
				return nil
			end,
			log = function() end,
			lockOf = function()
				return nil
			end,
			openTo = function()
				return true
			end,
			bump = function() end,
		}
		local ok, err = pcall(Signals.refresh, s, if state.noBlock then nil else net, function()
			return if state.held then {} else nil
		end, function()
			return state.occupied == true
		end)
		Signals.control = saved
		remove()
		assert(ok, err)
		local on, matches = lights(s)
		return on, matches, s.c.Icon
	end

	-- name, state, Rail Signal light and icon, Chain Signal light and icon
	local CASES = {
		{ "free", {}, "Green", "clear", "Green", "clear" },
		{ "reserved", { held = true }, "Yellow", "reserved", "Yellow", "reserved" },
		{
			"occupied",
			{ held = true, occupied = true },
			"Red",
			"occupied",
			"Red",
			"occupied",
		},
		{ "Force Red", { forceRed = true }, "Red", "forceRed", "Red", "forceRed" },
		{
			"Force Red while reserved",
			{ forceRed = true, held = true },
			"Red",
			"forceRed",
			"Red",
			"forceRed",
		},
		{
			"Force Red while occupied",
			{ forceRed = true, held = true, occupied = true },
			"Red",
			"forceRed",
			"Red",
			"forceRed",
		},
		{
			"an error",
			{ err = "Wire Mount Branch into a rail mount.", forceRed = true },
			"Red",
			"error",
			"Red",
			"error",
		},
		{ "no block", { noBlock = true }, "Red", "noNetwork", "Red", "noNetwork" },
		{ "some ways out free", { total = 2, free = 1 }, "Green", "clear", "Blue", "someFree" },
		{ "no way out free", { total = 2, free = 0 }, "Green", "clear", "Red", "noneFree" },
	}

	describe("signal lights", function()
		for _, case in CASES do
			local name, state = case[1], case[2]
			local rail, railIcon, chain, chainIcon = case[3], case[4], case[5], case[6]
			it(`match Color on a Rail Signal: {name}`, function()
				local on, matches, icon = run(false, state)
				expect(on).toBe(rail)
				expect(matches).toBe(true)
				expect(icon).toBe(Signals.ICONS[railIcon])
			end)
			it(`match Color on a Chain Signal: {name}`, function()
				local on, matches, icon = run(true, state)
				expect(on).toBe(chain)
				expect(matches).toBe(true)
				expect(icon).toBe(Signals.ICONS[chainIcon])
			end)
		end
		it("match Color on a signal of another mod: held, reserved, and a failed check", function()
			local function hold()
				return "a free exit"
			end
			local on, matches, icon = run(false, { kind = hold })
			expect(on).toBe("Red")
			expect(matches).toBe(true)
			expect(icon).toBe(Signals.ICONS.held)
			on, matches, icon = run(false, { kind = hold, held = true })
			expect(on).toBe("Yellow")
			expect(matches).toBe(true)
			expect(icon).toBe(Signals.ICONS.reserved)
			on, matches, icon = run(false, {
				kind = function()
					error("example failure for the test")
				end,
			})
			expect(on).toBe("Red")
			expect(matches).toBe(true)
			expect(icon).toBe(Signals.ICONS.error)
		end)
		it("show each state's icon in its color", function()
			expect(Signals.ICONS.error).toBe('<color="ff4"><icon>triangle-exclamation</></>')
			expect(Signals.ICONS.noNetwork).toBe('<color="999"><icon>plug-circle-xmark</></>')
			expect(Signals.ICONS.forceRed).toBe('<color="f44"><icon>ban</></>')
			expect(Signals.ICONS.occupied).toBe('<color="f44"><icon>circle-stop</></>')
			expect(Signals.ICONS.reserved).toBe('<color="fb3"><icon>circle-play</></>')
			expect(Signals.ICONS.clear).toBe('<color="4f4"><icon>circle-check</></>')
			expect(Signals.ICONS.someFree).toBe('<color="48f"><icon>circle-dot</></>')
			expect(Signals.ICONS.noneFree).toBe('<color="f44"><icon>circle-xmark</></>')
		end)
		it("change together when the signal changes", function()
			local s, net, B = signal(false)
			local occupied = false
			local function step()
				Signals.refresh(s, net, function()
					return nil
				end, function()
					return occupied
				end)
				return lights(s)
			end
			expect((step())).toBe("Green")
			occupied = true
			local on, matches = step()
			expect(on).toBe("Red")
			expect(matches).toBe(true)
			occupied = false
			expect((step())).toBe("Green")
		end)
	end)
end
