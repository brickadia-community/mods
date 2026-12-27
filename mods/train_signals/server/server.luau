--!nonstrict
-- train_signals: blocks and signals for the game's rails. The tick loop below runs every
-- part within the mod's share of lib_helpers' time pool: junction locks first, then the
-- trains that are due a look (most overdue first), the outputs of the signals, Stations,
-- and Train Controllers, building the network, route searches, coloring mounts, checking
-- the network for changes, and finding trains.

local Helpers = require("@lib_helpers/server/api")
local Network = require("./network")
local Signals = require("./signals")
local Trains = require("./trains")
local Control = require("./control")
local Routing = require("./routing")
local Stats = require("./stats")
local Stations = require("./stations")
local ColorTool = require("./color_tool")
local SignalTool = require("./signal_tool")
local Guide = require("./guide")

local S = require("./settings")

local report = Helpers.logger()

local share = Helpers.share("train_signals", {
	seconds = function()
		return S.tickSeconds
	end,
})

-- declared first, so the functions below see it
local router
router = Routing.new(Network.current, {
	blockTrains = function(B)
		local T = Control.occupantOf(B)
		if not T then
			return nil
		end
		local state, waited = Control.routeState(T)
		return {
			{
				id = T.id,
				state = state,
				waited = waited,
				onlyStop = state == "parked" and Stations.onlyStop(T),
			},
		}
	end,
	-- a junction the train has locked offers it only its locked branch: its followers take
	-- that branch whatever a new route says. Another train's lock fixes nothing: it holds
	-- the junction's block, so the lock is gone before this train can reserve it.
	branchFixed = function(M, side, trainId)
		local e = Control.lockOf(M.c, side)
		if e and e.train.id == trainId then
			return e.index
		end
		return nil
	end,
	-- the locks last only while the train holds the blocks they are in: a route that comes
	-- back round to a locked junction may take another branch there
	holds = function(B, trainId)
		local T = Control.holderOf(B)
		return T ~= nil and T.id == trainId
	end,
	-- for the test log: each search's time, and whether it built the graph first
	onSearch = function(last)
		if Control.recording() then
			Control.log("route_search", {
				train = last.key,
				status = last.status,
				seconds = last.seconds,
				slices = last.slices,
				maxSlice = last.maxSlice,
				cold = last.cold,
			})
		end
	end,
	onSwitch = function(key, old, new, oldCost, reason)
		local n = Network.current()
		local function mountId(st)
			local m = st and st.mount
			local M = m and n and n.mounts[m]
			return if M then M.id elseif type(m) == "table" then m.id else nil
		end
		local T = Trains.all()[key]
		Control.log("reroute", {
			train = key,
			station = T and T.station or nil,
			from = mountId(old and old.stop),
			to = mountId(new.stop),
			cost = new.cost,
			oldCost = oldCost,
			share = router.P.switchShare,
			-- held at a Chain Signal, on the timer, or off its route (a search not asked for
			-- by either)
			reason = reason or "off_route",
			-- the new route is cheaper enough, or the old one can no longer be driven
			why = if oldCost then "cheaper" else "blocked",
		})
	end,
})
Control.router = router
Control.routeHook = function(trainId, mount, side, count)
	return router:choose(trainId, mount, side, count)
end
Control.routeBranch = function(T, M, side)
	return router:branch(T.id, M, side)
end
Signals.control = {
	lockOf = Control.lockOf,
	chainExits = Control.chainExits,
	chainBlocksJob = Control.chainBlocksJob,
	chainBlocksStep = Control.chainBlocksStep,
	approachOf = Control.approachOf,
	openTo = Control.openTo,
	logStep = Control.logStep,
	log = Control.log,
	bump = Control.bump,
}

Network.onReplaced(Control.replaced)
Trains.onChanged(function(what, T, into)
	if what == "merged" then
		Control.merged(T, into)
		router:forget(T.id)
	elseif what == "gone" then
		Control.gone(T)
		router:forget(T.id)
	elseif what == "split" then
		-- into is the train T split off
		Control.split(T, into)
	end
end)

-- Logs a slice of a task that ran from t0 to t1, against the tick's time share.
local function slice(name: string, t0: number, t1: number)
	if Control.recording() then
		Control.log("slice", { task = name, seconds = t1 - t0, share = S.tickSeconds })
	end
end

local function tick()
	local t0 = os.clock()
	Control.tick()
	local tl = os.clock()
	Control.enforceLocks()
	local frame = Helpers.frame()
	local left = share:left()
	local deadline = t0 + left
	local tp = os.clock()
	local waiting = Control.pollDue(frame, deadline, share, Helpers.ownerOf)
	local t1 = os.clock()
	if Control.polledLast() > 0 then
		slice("poll", tp, t1)
	end
	local more = false
	more = Signals.update(
		Network.current(),
		Control.holderOf,
		Control.occupied,
		Control.takeDirty(),
		Control.takeTouched(),
		deadline
	) or more
	-- a bad Station from the Lua API must not stop the tick
	local ts = os.clock()
	local okS, errS = pcall(Stations.update)
	if not okS then
		report("updating the Stations failed: " .. tostring(errS))
	end
	local t2 = os.clock()
	local building = Network.pending()
	more = Network.step(deadline, Signals.list()) or more
	local t3 = os.clock()
	if building then
		slice("build", t2, t3)
	end
	-- also past the deadline, when it does a little: trains that wait for a route stand still,
	-- and those cost the most to look at, so the searches would never get a turn
	if router:busy() then
		local okR, busy, errR = pcall(router.step, router, deadline)
		if not okR then
			report("the route search failed: " .. tostring(busy))
		elseif errR then
			report("a route search failed: " .. errR)
		end
		more = (okR and busy) or more
		slice("route", t3, os.clock())
	end
	local t3r = os.clock()
	more = Network.paint(deadline) or more
	more = Signals.check(deadline) or more
	more = Network.sweep(deadline) or more
	local t4 = os.clock()
	more = Trains.step(deadline) or more
	local t5 = os.clock()
	share:spend((tp - t0) + (t5 - t1))
	Stats.add("occupancy", tl - t0)
	Stats.add("locks", tp - tl)
	Stats.add("poll", t1 - tp)
	Stats.add("signals", ts - t1)
	Stats.add("stations", t2 - ts)
	Stats.add("build", t3 - t2)
	Stats.add("route", t3r - t3)
	Stats.add("sweep", t4 - t3r)
	Stats.add("scan", t5 - t4)
	Stats.add("total", t5 - t0)
	-- for the test log: a tick that ran over the mod's share
	if t5 - t0 > S.tickSeconds and Control.recording() then
		Control.log("tick", { seconds = t5 - t0, share = S.tickSeconds })
	end
	if not more and not waiting then
		share:release()
	end
end

local ticker = Helpers.ticker(tick, { frame = Helpers.frame })
ticker:start()

Signals.start(function()
	ticker:ensure()
end)
Stations.start(function()
	ticker:ensure()
end)

ColorTool.start(share)
SignalTool.start()
Guide.start()

Helpers.addTests("train_signals", function()
	return require("./tests")
end)

-- the layout runs and the docs' example builds: minutes long, and only in world tsm2_cars
-- (see tests/layouts/init.luau and tests/layouts/examples.luau), so Helpers.testAll leaves
-- them out
Helpers.addTests("train_signals_layouts", function()
	return require("./tests/layouts")
end, { timeout = 1500, all = false })
Helpers.addTests("train_signals_examples", function()
	return require("./tests/layouts/examples")
end, { timeout = 1500, all = false })
