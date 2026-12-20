--!nonstrict
-- Layout U: a train that turns around lets go of the chain it holds. Two lines merge at J,
-- each through a Chain Signal (C on the main line, S1 on the siding), and the chain past
-- them runs to the Rail Signal at E1. U1 creeps toward C and holds the chain; U2 comes
-- along the siding and waits at S1. Then U1's Speed turns negative: it backs away from C,
-- lets go of the chain, and U2 takes it.

local Trains = require("../../api")
local Build = require("./build")

local U = {
	origin = { 96000, -40000 },
	nodes = {
		{ "W0", 0, 0, "E" },
		{ "W1", 3200, 0, "E" },
		{ "C", 6400, 0, "E" },
		{ "J", 9600, 0, "E" },
		{ "E1", 12800, 0, "E" },
		{ "E2", 16000, 0, "E" },
		{ "E3", 19200, 0, "E" },
		{ "S0", -3200, 3200, "E" },
		{ "S1", 3200, 3200, "E" },
	},
	chains = { { "W0", "W1", "C", "J", "E1", "E2", "E3" }, { "S0", "S1", "J" } },
	links = {},
	chainSignals = { { "C", "F" }, { "S1", "F" } },
	signals = { { "E1", "F" } },
	trains = {
		{ name = "U1", at = { 6150, 0 }, head = "E", cars = { "mm" }, speed = 2 },
		{ name = "U2", at = { 2600, 3200 }, head = "E", cars = { "mm" }, speed = 30 },
	},
}

-- seconds U1 may take to hold the chain with U2 waiting for it, and each step after that
local STEP_SECONDS = 20
-- U1's Speed once it is set to back away
local BACK_SPEED = -10

local function holds(t, id): boolean
	return t ~= nil and id ~= nil and table.find(t.held or {}, id) ~= nil
end

U.check = {
	start = function(W, _M, B)
		local S = { phase = "wait", at = os.clock(), running = true, problems = {} }
		S.chain = { Trains.blockOf(B.m.C, "Front"), Trains.blockOf(B.m.E1, "Front") }
		task.spawn(function()
			while S.running and S.phase ~= "done" do
				task.wait(0.2)
				local t1, t2 = nil, nil
				for _, t in Trains.trains() do
					local name = Build.nameOf(W, t)
					if name == "U1" then
						t1 = t
					elseif name == "U2" then
						t2 = t
					end
				end
				local now = os.clock()
				local inChain = holds(t1, S.chain[1]) or holds(t1, S.chain[2])
				if S.phase == "wait" then
					if
						holds(t1, S.chain[1])
						and holds(t1, S.chain[2])
						and t2
						and t2.speed < 0.3
						and t2.limit == "block"
						and not holds(t2, S.chain[1])
					then
						for _, f in W.cars.U1.followers do
							f.speed = BACK_SPEED
						end
						S.phase, S.at, S.setAt = "back", now, now
					end
				elseif S.phase == "back" then
					if not inChain then
						S.phase, S.at, S.freedAt = "freed", now, now
					end
				elseif S.phase == "freed" then
					if holds(t2, S.chain[1]) and holds(t2, S.chain[2]) then
						S.phase, S.takenAt = "done", now
					end
				end
				if S.phase ~= "done" and now - S.at > STEP_SECONDS then
					table.insert(S.problems, `stuck at {S.phase}`)
					S.phase = "done"
				end
				for _, t in { t1, t2 } do
					if t and t.error and not S.err then
						S.err = `{Build.nameOf(W, t)}: {t.error}`
					end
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
		local problems = S.problems
		if S.phase ~= "done" then
			table.insert(problems, `stopped at {S.phase}`)
		end
		if S.err then
			table.insert(problems, S.err)
		end
		local line = "turned"
		if S.freedAt and S.setAt then
			line ..= string.format(
				", chain freed %.1f s after U1 was set back",
				S.freedAt - S.setAt
			)
		end
		if S.takenAt and S.freedAt then
			line ..= string.format(", U2 took it %.1f s later", S.takenAt - S.freedAt)
		end
		return problems, line
	end,
}

return { U = U }
