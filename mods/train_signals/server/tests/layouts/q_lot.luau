--!nonstrict
-- Layout Q: a parking lot of four lanes whose Stations are all named D with no Limit, on a
-- loop with three W (work) Stations, for six trains on a wired D -> W -> D schedule that
-- stand DWELL seconds at each. Each lane's Station sits on the mount of the lane's exit
-- Chain Signal, as "Parking lots" in the docs builds it. Two tracks lead to the lot, an
-- upper and a lower one from diverge SD, each ending in a Chain Signal (UE, DE) before the
-- lot's diverge LD, so every lane has two ways in; LD splits into XU (lanes A and B) and XL
-- (lanes C and E), and the lanes merge again through MU and ML into LM. The loop runs
-- through the lot, so trains for W pass through a lane too.
--
-- Its check: no train waits at UE or DE for more than WAIT_SECONDS in a row while a lane
-- is free (no train holds it or stands in it), every lane takes a train, and the trains
-- make ROUNDS stops in the lot between them.

local Trains = require("../../api")

local WAIT_SECONDS = 10
local SAMPLE_SECONDS = 0.5
local ROUNDS = 5

local LANES = { "A", "B", "C", "E" }

local Q = {
	origin = { 72000, 0 },
	nodes = {
		{ "B0", 0, 0, "E" },
		{ "B1", 1600, 0, "E" },
		{ "SD", 3200, 0, "E" },
		{ "U0", 4800, -800, "E" },
		{ "U1", 6400, -800, "E" },
		{ "UE", 8000, -800, "E" },
		{ "D0", 4800, 800, "E" },
		{ "D1", 6400, 800, "E" },
		{ "DE", 8000, 800, "E" },
		{ "LD", 9600, 0, "E" },
		{ "XU", 11200, -800, "E" },
		{ "XL", 11200, 800, "E" },
		{ "LA0", 12800, -1200, "E" },
		{ "LA1", 16000, -1200, "E" },
		{ "LB0", 12800, -400, "E" },
		{ "LB1", 16000, -400, "E" },
		{ "LC0", 12800, 400, "E" },
		{ "LC1", 16000, 400, "E" },
		{ "LE0", 12800, 1200, "E" },
		{ "LE1", 16000, 1200, "E" },
		{ "MU", 17600, -800, "E" },
		{ "ML", 17600, 800, "E" },
		{ "LM", 19200, 0, "E" },
		{ "B2", 20800, 0, "E" },
		{ "B3", 22400, 0, "E" },
		{ "B4", 24000, 0, "E" },
		{ "R0", 24800, 800, "N" },
		{ "R1", 24800, 2400, "N" },
		{ "R2", 24800, 4000, "N" },
		{ "R3", 24800, 5600, "N" },
		{ "R4", 24800, 7200, "N" },
		{ "T0", 24000, 8000, "W" },
		{ "T1", 22400, 8000, "W" },
		{ "T2", 20800, 8000, "W" },
		{ "T3", 19200, 8000, "W" },
		{ "T4", 17600, 8000, "W" },
		{ "T5", 16000, 8000, "W" },
		{ "WK", 14400, 8000, "W" },
		{ "T6", 12800, 8000, "W" },
		{ "T7", 11200, 8000, "W" },
		{ "T8", 9600, 8000, "W" },
		{ "T9", 8000, 8000, "W" },
		{ "T10", 6400, 8000, "W" },
		{ "T11", 4800, 8000, "W" },
		{ "T12", 3200, 8000, "W" },
		{ "T13", 1600, 8000, "W" },
		{ "T14", 0, 8000, "W" },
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
			"SD",
			"U0",
			"U1",
			"UE",
			"LD",
			"XU",
			"LA0",
			"LA1",
			"MU",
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
			"T3",
			"T4",
			"T5",
			"WK",
			"T6",
			"T7",
			"T8",
			"T9",
			"T10",
			"T11",
			"T12",
			"T13",
			"T14",
			"L0",
			"L1",
			"L2",
			"L3",
			"L4",
			"B0",
		},
		{ "SD", "D0", "D1", "DE", "LD" },
		{ "LD", "XL", "LC0", "LC1", "ML", "LM" },
		{ "XU", "LB0", "LB1", "MU" },
		{ "XL", "LE0", "LE1", "ML" },
	},
	links = {},
	chainSignals = {
		{ "UE", "F" },
		{ "DE", "F" },
		{ "LA1", "F" },
		{ "LB1", "F" },
		{ "LC1", "F" },
		{ "LE1", "F" },
	},
	signals = {
		{ "B1", "F" },
		{ "U0", "F" },
		{ "D0", "F" },
		{ "LA0", "F" },
		{ "LB0", "F" },
		{ "LC0", "F" },
		{ "LE0", "F" },
		{ "LM", "F" },
		{ "B3", "F" },
		{ "R2", "F" },
		{ "T1", "F" },
		{ "T4", "F" },
		{ "WK", "F" },
		{ "T7", "F" },
		{ "T10", "F" },
		{ "T13", "F" },
		{ "L1", "F" },
		{ "L3", "F" },
	},
	stations = {
		{ name = "D", node = "LA1", limit = -1 },
		{ name = "D", node = "LB1", limit = -1 },
		{ name = "D", node = "LC1", limit = -1 },
		{ name = "D", node = "LE1", limit = -1 },
		-- three W Stations one after another, so fewer trains queue for one
		{ name = "W", node = "T4", limit = -1 },
		{ name = "W", node = "WK", limit = -1 },
		{ name = "W", node = "T10", limit = -1 },
	},
	lap = "LD",
	-- Q1, Q2, and Q3 stand in lanes A, B, and C at first, and Q1 leaves at once while the
	-- others stand their time, so they don't all queue to leave together; Q4, Q5, and Q6
	-- come to the lot one after another while most lanes are still taken
	trains = {
		{ name = "Q1", at = { 15700, -1200 }, head = "E", schedule = { "W", "D" } },
		{ name = "Q2", at = { 15700, -400 }, head = "E", schedule = { "D", "W" } },
		{ name = "Q3", at = { 15700, 400 }, head = "E", schedule = { "D", "W" } },
		{ name = "Q4", at = { -800, 6500 }, head = "S", schedule = { "D", "W" } },
		{ name = "Q5", at = { -800, 3000 }, head = "S", schedule = { "D", "W" } },
		{ name = "Q6", at = { -800, 1500 }, head = "S", schedule = { "D", "W" } },
	},
}
-- seconds the trains stand at each Station, so the lanes fill and trains queue for them
local DWELL = 15
for _, t in Q.trains do
	t.cars = { "mm", "f" }
	t.controllers = true
	t.dwell = DWELL
end

-- The block ids of the four lanes and the components of the lot's two Chain Signals.
local function lotOf(B)
	local lanes = {}
	for _, lane in LANES do
		local id = Trains.blockOf(B.m["L" .. lane .. "0"], "front")
		if id then
			lanes[lane] = id
		end
	end
	local chains = {}
	for _, s in Trains.signals() do
		if s.chain and (s.mount == B.m.UE or s.mount == B.m.DE) then
			chains[s.component] = true
		end
	end
	return lanes, chains
end

Q.check = {
	start = function(_W, M, B)
		local S = {
			on = true,
			M = M,
			-- samples of a train standing at the lot's Chain Signals, any lane free or not, and
			-- at any signal; the lot's Chain Signals found
			atLot = 0,
			atSignal = 0,
			lotSignals = 0,
			-- per train: seconds it has waited at the lot with a lane free, in a row
			waited = {},
			worst = 0,
			worstTrain = nil,
			arrived = 0,
			byLane = { A = 0, B = 0, C = 0, E = 0 },
			laneOf = {},
			samples = 0,
		}
		for _, lane in LANES do
			S.laneOf[B.m["L" .. lane .. "1"]] = lane
		end
		S.stopArrived = Trains.onArrived(function(e)
			local lane = S.laneOf[e.mount]
			if lane then
				S.byLane[lane] += 1
				S.arrived += 1
			end
		end)
		task.spawn(function()
			while S.on do
				task.wait(SAMPLE_SECONDS)
				if not S.on then
					break
				end
				pcall(function()
					local lanes, chains = lotOf(B)
					local list = Trains.trains()
					local busy = {}
					for _, T in list do
						for _, F in T.followers do
							if F.block then
								busy[F.block] = true
							end
						end
					end
					local free = false
					for _, id in lanes do
						if not busy[id] and Trains.holderOf(id) == nil then
							free = true
						end
					end
					S.samples += 1
					local found = 0
					for _ in chains do
						found += 1
					end
					S.lotSignals = math.max(S.lotSignals, found)
					for _, T in list do
						local atLot = T.limit == "block" and T.signal ~= nil and chains[T.signal]
						if T.limit == "block" and T.signal ~= nil and T.speed < 0.3 then
							S.atSignal += 1
							if atLot then
								S.atLot += 1
							end
						end
						if atLot and free and T.speed < 0.3 then
							local w = (S.waited[T.id] or 0) + SAMPLE_SECONDS
							S.waited[T.id] = w
							if w > S.worst then
								S.worst, S.worstTrain = w, T.name or tostring(T.id)
							end
						else
							S.waited[T.id] = 0
						end
					end
				end)
			end
		end)
		return S
	end,
	done = function(S)
		if S.arrived < ROUNDS then
			return false
		end
		for _, lane in LANES do
			if S.byLane[lane] == 0 then
				return false
			end
		end
		return true
	end,
	finish = function(S)
		S.on = false
		if S.stopArrived then
			S.stopArrived()
		end
		local problems = {}
		if S.worst > WAIT_SECONDS then
			table.insert(
				problems,
				string.format(
					"%s waited %.1f s at the lot with a lane free",
					tostring(S.worstTrain),
					S.worst
				)
			)
		end
		for _, lane in LANES do
			if S.byLane[lane] == 0 then
				table.insert(problems, `no train parked in lane {lane}`)
			end
		end
		if S.arrived < ROUNDS then
			table.insert(problems, `{S.arrived} stops in the lot, fewer than {ROUNDS}`)
		end
		-- the times a train at a Chain Signal took another way because its own was taken
		local switched = 0
		for _, r in S.M.records do
			if r.kind == "reroute" and r.reason == "chain_wait" then
				switched += 1
			end
		end
		return problems,
			string.format(
				"parked: lane A %d, B %d, C %d, E %d; standing at a signal %.1f s, at the "
					.. "lot's %d Chain Signals %.1f s, longest with a lane free %.1f s; ways "
					.. "switched at a Chain Signal %d",
				S.byLane.A,
				S.byLane.B,
				S.byLane.C,
				S.byLane.E,
				S.atSignal * SAMPLE_SECONDS,
				S.lotSignals,
				S.atLot * SAMPLE_SECONDS,
				S.worst,
				switched
			)
	end,
}

return { Q = Q }
