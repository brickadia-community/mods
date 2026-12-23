--!nonstrict
-- The signals' wire checks: which mount and side a signal's Mount wire picks, and the
-- error each wiring shows.

local Signals = require("../signals")
local Network = require("../network")

local FRONT, BACK = Network.FRONT, Network.BACK

return function(T)
	local describe, it, expect = T.describe, T.it, T.expect

	local function railMount()
		return { alive = true, type = { name = "BrickComponentType_RailMount" } }
	end

	-- A signal record whose Mount output is wired to each { target, input name } pair.
	local function signal(wires)
		local out = {}
		for _, w in wires do
			table.insert(
				out,
				{ output = { name = "Mount" }, target = w[1], input = { name = w[2] } }
			)
		end
		return { id = 1, c = { alive = true, outputWires = out }, wireErr = "", shown = {} }
	end

	local M = Signals.MESSAGES

	describe("signal wires", function()
		it("takes the Front from Forward Branch and the Back from Backward Branch", function()
			local m = railMount()
			local s = signal({ { m, "forwardBranch" } })
			expect(Signals.resolve(s)).toBe(true)
			expect(s.mount).toBe(m)
			expect(s.side).toBe(FRONT)
			expect(s.wireErr).toBe("")
			s = signal({ { m, "backwardBranch" } })
			Signals.resolve(s)
			expect(s.side).toBe(BACK)
		end)
		it("says so when Mount Branch goes nowhere, or into something else", function()
			local s = signal({})
			Signals.resolve(s)
			expect(s.wireErr).toBe(M.NOT_WIRED)
			s = signal({
				{
					{ alive = true, type = { name = "BrickComponentType_Button" } },
					"forwardBranch",
				},
			})
			Signals.resolve(s)
			expect(s.mount).toBeNil()
			expect(s.wireErr).toBe(M.NOT_WIRED)
		end)
		it("refuses a wire into two sides", function()
			local m = railMount()
			local s = signal({ { m, "forwardBranch" }, { m, "backwardBranch" } })
			Signals.resolve(s)
			expect(s.mount).toBeNil()
			expect(s.wireErr).toBe(M.TWO_SIDES)
		end)
		it("tells when the mount or side changed", function()
			local m = railMount()
			local s = signal({ { m, "forwardBranch" } })
			expect(Signals.resolve(s)).toBe(true)
			expect(Signals.resolve(s)).toBe(false)
		end)
	end)

	describe("signal kinds other mods add", function()
		-- A signal of a kind with holds, asked once: whether it holds, and whether that failed.
		local function ask(holds): string
			local id = "train_signals:test_kind"
			local remove = Signals.addKind(id, holds)
			local s = { id = 1, c = { alive = true }, kind = id, shown = {}, wireErr = "" }
			local ok, hold, failed = pcall(Signals.askKind, s, nil)
			remove()
			assert(ok, hold)
			return `{hold} {failed}`
		end
		it("hold trains when their check says so", function()
			expect(ask(nil)).toBe("false false")
			expect(ask(function()
				return nil
			end)).toBe("false false")
			expect(ask(function()
				return false
			end)).toBe("false false")
			expect(ask(function()
				return true
			end)).toBe("true false")
			expect(ask(function()
				return "a free exit"
			end)).toBe("a free exit false")
			expect(ask(function()
				return ""
			end)).toBe("true false")
		end)
		it("hold trains when their check fails", function()
			expect(ask(function()
				error("example failure for the test")
			end)).toBe("true true")
			expect(ask(function()
				return 3
			end)).toBe("true true")
			expect(ask(function()
				coroutine.yield()
				return false
			end)).toBe("true true")
		end)
		it("cut a long text without splitting a letter", function()
			local got = ask(function()
				return string.rep("Ö", 200)
			end)
			expect(#got < 100).toBe(true)
			expect(utf8.len(got) ~= nil).toBe(true)
		end)
		it("keep a kind added again when the first is taken away", function()
			local id = "train_signals:test_kind"
			local s = { id = 1, c = { alive = true }, kind = id, shown = {}, wireErr = "" }
			local first = Signals.addKind(id, function()
				return true
			end)
			local second = Signals.addKind(id, function()
				return "second"
			end)
			first()
			local held = Signals.askKind(s, nil)
			second()
			local after = Signals.askKind(s, nil)
			expect(held).toBe("second")
			expect(after).toBe(false)
		end)
	end)

	describe("a check that looks at the signals after", function()
		local ID = "train_signals:test_kind"
		-- Runs fn(t) with an entry signal of a kind with holds and a signal after it, exit.
		-- t.train is the train coming up to the entry, and t.inExit the one in exit's block.
		local function with(holds, fn)
			local B, M = { id = 1 }, { sides = { {}, {} }, sig = {}, upright = true }
			local N = { sides = { {}, {} }, sig = {}, upright = true }
			local L = { a = M, as = FRONT, b = N, bs = BACK, block = B }
			local past = { a = N, as = FRONT, b = M, bs = BACK, block = { id = 2 } }
			M.sides[FRONT], N.sides[BACK] = { L }, { L }
			N.sides[FRONT], M.sides[BACK] = { past }, { past }
			M.c, N.c = {}, {}
			local function signal(at)
				local s = { c = { alive = true }, wireErr = "", shown = {}, side = FRONT }
				s.mount = at.c
				at.sig[FRONT] = s
				return s
			end
			local t = { entry = signal(M), exit = signal(N) }
			t.entry.kind, t.entry.hold = ID, false
			local net = {
				mounts = { [M.c] = M, [N.c] = N },
				signals = { [t.entry.c] = t.entry, [t.exit.c] = t.exit },
				sigBlock = { [t.entry] = B, [t.exit] = past.block },
				sigErr = {},
			}
			t.net = net
			local function inside(X)
				return if X == past.block then t.inExit else nil
			end
			function t.refresh(s, keep: boolean?, off: boolean?)
				Signals.refresh(s, if off then nil else net, function()
					return nil
				end, function(X)
					return inside(X) ~= nil
				end, keep)
			end
			local control = Signals.control
			Signals.control = {
				approachOf = function(s)
					return if s == t.entry then t.train else nil
				end,
				lockOf = function() end,
				openTo = function(X, U)
					return inside(X) == nil or inside(X) == U
				end,
				bump = function() end,
			}
			Signals.all[t.entry.c], Signals.all[t.exit.c] = t.entry, t.exit
			t.remove = Signals.addKind(ID, holds)
			local ok, err = pcall(fn, t)
			t.remove()
			Signals.all[t.entry.c], Signals.all[t.exit.c] = nil, nil
			Signals.control = control
			assert(ok, err)
		end
		-- holds trains while the signal after is taken
		local function untilFree(t)
			return function(signal)
				return not Signals.infosAfter(signal.component, t().net)[1].free
			end
		end
		local function run(fn)
			local at
			with(
				untilFree(function()
					return at
				end),
				function(t)
					at = t
					fn(t)
				end
			)
		end

		it("runs again when one of them changes", function()
			run(function(t)
				t.refresh(t.exit)
				t.refresh(t.entry)
				expect(t.entry.hold).toBe(false)
				expect(Signals.isDueAgain(t.entry)).toBe(false)
				t.inExit = { id = 1 }
				t.refresh(t.exit)
				expect(Signals.isDueAgain(t.entry)).toBe(true)
				t.refresh(t.entry)
				expect(t.entry.hold).toBe(true)
			end)
		end)
		it("counts the blocks of the train coming up to it as free", function()
			run(function(t)
				t.train = { id = 1 }
				t.inExit = t.train
				t.refresh(t.entry)
				expect(t.entry.hold).toBe(false)
				t.inExit = { id = 2 }
				t.refresh(t.entry)
				expect(t.entry.hold).toBe(true)
			end)
			-- outside a check, a block with any train in it is taken
			run(function(t)
				t.train = { id = 1 }
				t.inExit = t.train
				expect(Signals.infosAfter(t.entry.c, t.net)[1].free).toBe(false)
			end)
		end)
		it("still gets a signal that was just removed, as taken", function()
			run(function(t)
				t.refresh(t.entry)
				Signals.all[t.exit.c] = nil
				t.refresh(t.entry)
				expect(t.entry.hold).toBe(true)
				expect(t.entry.failed).toBe(false)
				expect(#(Signals.infosAfter(t.exit.c, t.net) :: any)).toBe(1)
			end)
		end)
		it("lets nobody past before it ran on the signal's network", function()
			run(function(t)
				t.refresh(t.entry, false, true)
				expect(t.entry.hold).toBe(true)
				t.refresh(t.entry)
				expect(t.entry.hold).toBe(false)
			end)
		end)
		it("runs about once a second while nothing changes", function()
			local ran = 0
			with(function()
				ran += 1
				return false
			end, function(t)
				t.refresh(t.entry)
				for _ = 1, 5 do
					t.refresh(t.entry, true)
				end
				expect(ran).toBe(1)
				t.entry.askedAt -= 2
				t.refresh(t.entry, true)
				expect(ran).toBe(2)
				t.refresh(t.entry)
				expect(ran).toBe(3)
			end)
		end)
		it("can't add or remove signals", function()
			local at
			with(function()
				at.remove()
			end, function(t)
				at = t
				t.refresh(t.entry)
				expect(t.entry.hold).toBe(true)
				expect(t.entry.failed).toBe(true)
				expect(t.entry.c.Icon).toBe(Signals.ICONS.error)
			end)
			with(function()
				Signals.addKind(ID, nil)
			end, function(t)
				t.refresh(t.entry)
				expect(t.entry.failed).toBe(true)
			end)
		end)
		it("may fail with an error that has no text", function()
			with(function()
				error(setmetatable({}, {
					__tostring = function()
						error("example failure for the test")
					end,
				}))
			end, function(t)
				t.refresh(t.entry)
				expect(t.entry.failed).toBe(true)
			end)
		end)
	end)

	describe("the signals after one", function()
		-- Mounts by name joined Front to Back; signals at the Fronts and Backs named.
		local function net(rails, fronts, backs)
			local n = { mounts = {}, sigBlock = {}, signals = {}, sigErr = {} }
			local at = {}
			local function mount(name: string)
				if not at[name] then
					at[name] = { c = { name = name }, sides = { {}, {} }, sig = {}, upright = true }
					n.mounts[at[name].c] = at[name]
				end
				return at[name]
			end
			for _, r in rails do
				local a, b = mount(r[1]), mount(r[2])
				local L = { a = a, as = FRONT, b = b, bs = BACK, block = { id = 1 } }
				table.insert(a.sides[FRONT], L)
				table.insert(b.sides[BACK], L)
			end
			local signals = {}
			for side, names in { [FRONT] = fronts, [BACK] = backs or {} } do
				for _, name in names do
					local M = mount(name)
					local s = {
						c = { alive = true, name = name },
						mount = M.c,
						side = side,
						wireErr = "",
						shown = {},
					}
					M.sig[side] = s
					signals[name] = s
					n.signals[s.c] = s
					local first = M.sides[side][1]
					n.sigBlock[s] = first and first.block
				end
			end
			return n, signals
		end
		local function names(n, signals, from: string): string
			local out = {}
			for _, s in Signals.after(signals[from], n) do
				table.insert(out, s.c.name)
			end
			return table.concat(out, " ")
		end
		it("are those at the ends of its block, on every branch", function()
			local n, s = net({
				{ "in", "d" },
				{ "d", "a" },
				{ "d", "m" },
				{ "m", "b" },
				{ "a", "past" },
				{ "b", "past" },
			}, { "in", "a", "b", "past" })
			expect(names(n, s, "in")).toBe("a b")
			expect(names(n, s, "a")).toBe("past")
			expect(names(n, s, "past")).toBe("")
		end)
		it("leave out a way that runs into the back of a signal", function()
			local n, s = net({ { "in", "d" }, { "d", "a" }, { "d", "b" }, { "b", "c" } }, {
				"in",
				"a",
				"c",
			}, { "b" })
			expect(names(n, s, "in")).toBe("a")
		end)
		it("end in a loop with no other signal", function()
			local n, s = net({ { "in", "d" }, { "d", "e" }, { "e", "in" } }, { "in" })
			expect(names(n, s, "in")).toBe("")
		end)
	end)

	describe("signal errors", function()
		local function net(Mrec, s, dup)
			return { mounts = { [s.mount] = Mrec }, sigErr = { [s] = dup } }
		end
		it("shows the wire's error first", function()
			local s = signal({})
			Signals.resolve(s)
			expect(Signals.errorOf(s, nil)).toBe(M.NOT_WIRED)
		end)
		it("shows a mount that doesn't stand upright, and a side with no rails", function()
			local m = railMount()
			local s = signal({ { m, "forwardBranch" } })
			Signals.resolve(s)
			local lying = { upright = false, sides = { { {} }, {} } }
			expect(Signals.errorOf(s, net(lying, s))).toBe(M.NOT_UPRIGHT)
			local bare = { upright = true, sides = { {}, { {} } } }
			expect(Signals.errorOf(s, net(bare, s))).toBe(M.NO_RAILS)
			local good = { upright = true, sides = { { {} }, {} } }
			expect(Signals.errorOf(s, net(good, s))).toBe("")
		end)
		it("shows the build's error for a second signal on one side", function()
			local m = railMount()
			local s = signal({ { m, "forwardBranch" } })
			Signals.resolve(s)
			local good = { upright = true, sides = { { {} }, {} } }
			expect(Signals.errorOf(s, net(good, s, "taken"))).toBe("taken")
		end)
	end)
end
