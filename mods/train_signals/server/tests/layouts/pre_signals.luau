--!nonstrict
-- Layout PS: signal kinds another mod adds (Trains.addSignalKind), with the gates of
-- train_pre_signals. A loop with one W platform and three D platforms: an Entry Signal at B1
-- stands before diverge LD, which leads to platform A past the Exit Signal at LA0, and to a
-- second diverge past the Combo Signal at LX, with the Exit Signals of platforms B and C
-- after it. The check keeps every exit red at first, so a train waits at the entry; opens
-- one that the train isn't on its way to; and opens the rest once the train took it.

local Trains = require("../../api")

local ENTRY = "train_pre_signals:entry_signal_gate"
local EXIT = "train_pre_signals:exit_signal_gate"
local COMBO = "train_pre_signals:combo_signal_gate"

local PS = {
	origin = { -48000, 0 },
	nodes = {
		{ "B0", 0, 0, "E" },
		{ "B1", 1600, 0, "E" },
		{ "LD", 3200, 0, "E" },
		{ "LA0", 4800, -800, "E" },
		{ "LA1", 8000, -800, "E" },
		{ "LX", 4600, 400, "E" },
		{ "LB0", 6000, 0, "E" },
		{ "LB1", 8000, 0, "E" },
		{ "LC0", 6000, 800, "E" },
		{ "LC1", 8000, 800, "E" },
		{ "LM", 9600, 0, "E" },
		{ "B2", 11200, 0, "E" },
		{ "B3", 12800, 0, "E" },
		{ "B4", 14400, 0, "E" },
		{ "R0", 15200, 800, "N" },
		{ "R1", 15200, 2400, "N" },
		{ "R2", 15200, 4000, "N" },
		{ "R3", 15200, 5600, "N" },
		{ "R4", 15200, 7200, "N" },
		{ "T0", 14400, 8000, "W" },
		{ "T1", 12800, 8000, "W" },
		{ "T2", 11200, 8000, "W" },
		{ "WK", 8800, 8000, "W" },
		{ "T3", 7200, 8000, "W" },
		{ "T4", 4800, 8000, "W" },
		{ "T5", 3200, 8000, "W" },
		{ "T6", 1600, 8000, "W" },
		{ "T7", 0, 8000, "W" },
		{ "L0", -800, 7200, "S" },
		{ "L1", -800, 5600, "S" },
		{ "L2", -800, 4000, "S" },
		{ "L3", -800, 2400, "S" },
		{ "L4", -800, 800, "S" },
	},
	chains = {
		{
			"B0",
			"B1",
			"LD",
			"LX",
			"LB0",
			"LB1",
			"LM",
			"B2",
			"B3",
			"B4",
			"R0",
			"R1",
			"R2",
			"R3",
			"R4",
			"T0",
			"T1",
			"T2",
			"WK",
			"T3",
			"T4",
			"T5",
			"T6",
			"T7",
			"L0",
			"L1",
			"L2",
			"L3",
			"L4",
			"B0",
		},
		{ "LD", "LA0", "LA1", "LM" },
		{ "LX", "LC0", "LC1", "LM" },
	},
	links = {},
	chainSignals = {
		{ "LA1", "F" },
		{ "LB1", "F" },
		{ "LC1", "F" },
	},
	signals = {
		{ "LM", "F" },
		{ "B3", "F" },
		{ "R2", "F" },
		{ "T2", "F" },
		{ "WK", "F" },
		{ "T5", "F" },
		{ "L1", "F" },
		{ "L3", "F" },
	},
	otherSignals = {
		{ "B1", "F", ENTRY },
		{ "LX", "F", COMBO },
		{ "LA0", "F", EXIT },
		{ "LB0", "F", EXIT },
		{ "LC0", "F", EXIT },
	},
	stations = {
		{ name = "D", node = "LA1", limit = -1 },
		{ name = "D", node = "LB1", limit = -1 },
		{ name = "D", node = "LC1", limit = -1 },
		{ name = "W", node = "WK", limit = -1 },
	},
	lap = "LD",
	trains = {
		{
			name = "PS1",
			at = { -800, 3400 },
			head = "S",
			cars = { "mm", "f" },
			controllers = true,
			schedule = { "D", "W" },
		},
		{
			name = "PS2",
			at = { 4400, 8000 },
			head = "W",
			cars = { "mm", "f" },
			controllers = true,
			schedule = { "D", "W" },
		},
		{
			name = "PS3",
			at = { 15200, 3500 },
			head = "N",
			cars = { "mm", "f" },
			controllers = true,
			schedule = { "W", "D" },
		},
	},
}

-- the platforms: the node of each one's exit, and of its Station
local PLATFORMS = { { "LA0", "LA1" }, { "LB0", "LB1" }, { "LC0", "LC1" } }
-- seconds a train stands at the entry with every exit red, and each step may take
local WAIT_SECONDS = 5
local STEP_SECONDS = 60
-- seconds the entry's light may be behind the exits
local LATE_SECONDS = 0.5
local SAMPLE = 0.1

PS.check = {
	start = function(W, _M, B)
		local entry, combo = B.signals.B1F, B.signals.LXF
		local S = { phase = "hold", at = os.clock(), running = true, problems = {}, waits = {} }
		local function problem(s: string)
			if not table.find(S.problems, s) then
				table.insert(S.problems, s)
			end
		end
		local function open(node: string, on: boolean)
			B.signals[node .. "F"].ForceRed = not on
		end
		for _, p in PLATFORMS do
			open(p[1], false)
		end
		local wrong, stood = {}, nil
		task.spawn(function()
			while S.running do
				task.wait(SAMPLE)
				local now = os.clock()
				local at = {}
				for _, s in Trains.signals() do
					at[s.component] = s
				end
				local function free(node: string): boolean
					return at[B.signals[node .. "F"]].free
				end
				-- the lights against the exits, once the network has the signals
				if at[entry] and at[entry].block then
					local out = {
						[combo] = free("LB0") or free("LC0"),
						[entry] = free("LA0") or (free("LX") and (free("LB0") or free("LC0"))),
					}
					for c, some in out do
						local want = if at[c].free and some then "green" else nil
						local bad = (want == "green" and at[c].light ~= "green")
							or (not some and at[c].light == "green")
						wrong[c] = if bad then wrong[c] or now else nil
						if bad and now - wrong[c] > LATE_SECONDS then
							local name = if c == entry then "the entry" else "the combo"
							problem(`{name} shows {at[c].light} against its exits`)
						end
					end
				end
				local held = nil
				for _, t in Trains.trains() do
					if t.signal == entry and t.speed < 0.3 and t.limit == "red" then
						held = t
						S.waits[t.waitingFor] = true
					end
				end
				if S.phase == "hold" then
					stood = held and (stood or now) or nil
					if held and stood and now - stood > WAIT_SECONDS then
						S.train = held.id
						for i = #PLATFORMS, 1, -1 do
							if B.m[PLATFORMS[i][2]] ~= held.routedTo then
								S.opened = PLATFORMS[i]
								break
							end
						end
						S.changed = held.routedTo ~= nil
						open(S.opened[1], true)
						S.phase, S.at = "one", now
					end
				elseif S.phase == "one" then
					local lane = Trains.blockOf(B.m[S.opened[1]], "Front")
					local inside = Trains.blockOf(B.m.B1, "Front")
					for _, t in Trains.trains() do
						if t.id == S.train and not S.entered and table.find(t.held, inside) then
							S.entered = true
							if t.routedTo ~= B.m[S.opened[2]] then
								problem("the train went in on its way to a platform that was taken")
							end
						end
						if t.id == S.train and t.parked == "D" then
							if not table.find(t.held, lane) then
								problem("the train that waited stopped at another platform")
							end
							for _, p in PLATFORMS do
								open(p[1], true)
							end
							S.took = now - S.at
							S.phase, S.at = "done", now
						end
					end
				end
				if S.phase ~= "done" and now - S.at > STEP_SECONDS then
					problem(`stuck at {S.phase}`)
					for _, p in PLATFORMS do
						open(p[1], true)
					end
					S.phase = "done"
				end
			end
		end)
		return S
	end,
	done = function(S)
		return S.phase == "done"
	end,
	finish = function(S)
		S.running = false
		local waits = {}
		for w in S.waits do
			table.insert(waits, w)
		end
		if table.concat(waits, ", ") ~= "a free exit" then
			table.insert(S.problems, `waited for "{table.concat(waits, ", ")}"`)
		end
		if not S.changed then
			table.insert(S.problems, "the train at the entry had no platform to change from")
		end
		return S.problems,
			string.format(
				"held at the entry, then at the platform opened %.1f s later",
				S.took or -1
			)
	end,
}

-- Layout PL: one train on a loop with an Entry Signal, two platforms with Exit Signals, and
-- no other signal. The platforms and the way back are one block, which the train is still in
-- when it comes to the entry: that block is free to it, so it goes round and round.
local PL = {
	origin = { -48000, 0 },
	nodes = {
		{ "B0", 0, 0, "E" },
		{ "B1", 1600, 0, "E" },
		{ "LD", 3200, 0, "E" },
		{ "LA0", 4800, 0, "E" },
		{ "LA1", 6400, 0, "E" },
		{ "LC0", 4800, 800, "E" },
		{ "LC1", 6400, 800, "E" },
		{ "LM", 8000, 0, "E" },
		{ "R0", 8800, 800, "N" },
		{ "R1", 8800, 2400, "N" },
		{ "T0", 8000, 3200, "W" },
		{ "T1", 6400, 3200, "W" },
		{ "T2", 4800, 3200, "W" },
		{ "T3", 3200, 3200, "W" },
		{ "T4", 1600, 3200, "W" },
		{ "T5", 0, 3200, "W" },
		{ "L0", -800, 2400, "S" },
		{ "L1", -800, 800, "S" },
	},
	chains = {
		{
			"B0",
			"B1",
			"LD",
			"LA0",
			"LA1",
			"LM",
			"R0",
			"R1",
			"T0",
			"T1",
			"T2",
			"T3",
			"T4",
			"T5",
			"L0",
			"L1",
			"B0",
		},
		{ "LD", "LC0", "LC1", "LM" },
	},
	links = {},
	signals = {},
	otherSignals = {
		{ "B1", "F", ENTRY },
		{ "LA0", "F", EXIT },
		{ "LC0", "F", EXIT },
	},
	lap = "LD",
	trains = {
		{ name = "PL1", at = { 4000, 3200 }, head = "W", cars = { "mm", "f" }, controllers = 1 },
	},
}

return { PS = PS, PL = PL }
