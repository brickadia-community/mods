--!nonstrict
-- Makes layout runs: builds each run's layouts in the world, runs their trains, and counts
-- what went wrong from the mod's events and the watch. Run.suite gives the tests function of
-- a set of runs; init.luau and examples.luau are its two sets.
--
-- A run is a table of: name; keys, the layouts built together; seconds, the longest the
-- trains run; least, the shortest; crossings, the junction crossings the run must reach;
-- stops, whether its layouts have stations, so each train (unless trainStops is false) and
-- each station must stop once or more; cars, car changes by train name; split, a train to
-- uncouple; rebuild, seconds between network rebuilds; and needs, a gate of another mod: the
-- run is skipped in a world without it.
--
-- A layout may also have:
--   extra = function(W, B)                 builds more once its trains are on the rails, and
--                                          gives what failed
--   check = { start, done, finish }        its own checks while the run goes: start(W, M, B)
--                                          gives a state, done(state) whether the run may end,
--                                          and finish(state) the problems and a line for the
--                                          log

local Trains = require("../../api")
local Build = require("./build")
local Watch = require("./watch")
local Check = require("./check")
local Split = require("./split")

local Run = {}

-- seconds a train may stand still with somewhere to go before it counts as stalled
local STALL_SECONDS = 60
-- seconds the trains stand after they're placed, and the most the network may take to build
local SETTLE_SECONDS = 4
local NETWORK_SECONDS = 30
-- seconds a run takes beside its trains' time: building, settling, and taking it away
local OVERHEAD_SECONDS = 25

-- The layouts of run r, with its car changes made on copies.
local function layoutsOf(LAYOUTS, r)
	local out = {}
	for _, key in r.keys do
		local L = LAYOUTS[key]
		if r.cars then
			L = table.clone(L)
			L.trains = table.clone(L.trains)
			for i, t in L.trains do
				if r.cars[t.name] then
					L.trains[i] = table.clone(t)
					L.trains[i].cars = r.cars[t.name]
				end
			end
		end
		out[key] = L
	end
	return out
end

-- The bogies run r puts on the rails, and the cars its layouts take beside them.
local function bogies(LAYOUTS, r): number
	local n = 0
	for _, L in layoutsOf(LAYOUTS, r) do
		for _, t in L.trains do
			for _, car in t.cars do
				n += #car
			end
		end
		n += L.extraCars or 0
	end
	return n
end

-- Waits until the mod's network holds every mount the build placed.
local function awaitNetwork(W)
	local want = 0
	for _, B in W.built do
		want += B.placed.mounts
	end
	local t0 = os.clock()
	while os.clock() - t0 < NETWORK_SECONDS do
		if Trains.network().mounts >= want then
			return true
		end
		task.wait(0.25)
	end
	return false
end

-- Makes run r; gives its problems (empty when it passed), a line for the log, and the
-- watch's records.
local function run(LAYOUTS, r, cars, keep: boolean): ({ string }, string, { any }?)
	local problems = {}
	local function add(s: string)
		table.insert(problems, s)
	end
	local W = Build.new(layoutsOf(LAYOUTS, r), cars)
	local M, stopSplit, rebuilding = nil, nil, false
	local checks = {}
	local ok, err = pcall(function()
		for _, key in r.keys do
			local B = Build.layout(W, key)
			for _, f in B.failed do
				add(`{key}: {f} failed`)
			end
		end
		for _, key in r.keys do
			local _, failed = Build.trains(W, key)
			for _, f in failed do
				add(`{key}: {f} failed`)
			end
			local L = W.layouts[key]
			if L.extra then
				for _, f in L.extra(W, W.built[key]) do
					add(`{key}: {f} failed`)
				end
			end
		end
		task.wait(SETTLE_SECONDS)
		if not awaitNetwork(W) then
			add(`the network wasn't built in {NETWORK_SECONDS} s`)
		end
		local declared = 0
		for _, key in r.keys do
			for _, v in Build.validate(W, key) do
				add(`{key}: {v}`)
			end
			local x = Build.crossings(W, key)
			declared += x.declared
			for _, id in x.undeclared do
				add(`{key}: rails {id} cross or touch, undeclared`)
			end
			for _, id in x.missing do
				add(`{key}: rails {id} don't cross or touch`)
			end
		end
		local modCrossings = Trains.network().crossings
		if modCrossings ~= declared then
			add(`the mod finds {modCrossings} crossings, not {declared}`)
		end
		M = Watch.start(W, r.keys)
		for _, key in r.keys do
			local C = W.layouts[key].check
			if C then
				table.insert(checks, { key = key, C = C, state = C.start(W, M, W.built[key]) })
			end
		end
		if r.split then
			stopSplit = Split.start(W, M, r.split.train, r.split.seconds, r.split.apart)
		end
		if r.rebuild then
			rebuilding = true
			task.spawn(function()
				while rebuilding do
					task.wait(r.rebuild)
					if rebuilding then
						Trains.rebuild()
						M.emit({ kind = "chaos", action = "rebuild" })
					end
				end
			end)
		end
		local t0 = os.clock()
		while true do
			task.wait(1)
			local took = os.clock() - t0
			local done = took >= (r.least or 0)
			if r.crossings then
				done = done and Check.crossings(M.records, M.followers) >= r.crossings
			end
			if r.stops then
				done = done and Check.short(M.records, 1, r.trainStops ~= false) == 0
			end
			for _, c in checks do
				done = done and c.C.done(c.state)
			end
			if done then
				-- a moment more, so the watch reads the counters once after the last stop
				task.wait(2)
				break
			end
			if took >= r.seconds then
				break
			end
		end
	end)
	rebuilding = false
	if stopSplit then
		stopSplit()
	end
	if M then
		Watch.stop(M)
	end
	if not ok then
		add("the run stopped: " .. tostring(err))
	end
	local line = "not run"
	if M then
		local counts = Check.counts(M.records, {
			followers = M.followers,
			stall = STALL_SECONDS,
			names = M.names,
			stations = r.stops == true,
			trainStops = r.trainStops,
		})
		for _, c in counts do
			if c[2] ~= 0 then
				add(`{c[1]} {c[2]}` .. if c[3] then ` ({c[3]})` else "")
			end
		end
		local crossed = Check.crossings(M.records, M.followers)
		local stops = #Check.stationStops(M.records)
		-- a run in which nothing happens passes nothing
		if r.crossings and crossed < r.crossings then
			add(`junction crossings {crossed}, fewer than {r.crossings}`)
		end
		if r.stops and stops == 0 then
			add("no station stops")
		end
		if r.split then
			local uncoupled, errors = 0, {}
			for _, x in M.records do
				if x.kind == "chaos" and x.action == "uncouple" then
					uncoupled += 1
				elseif x.kind == "chaos" and x.action == "error" then
					table.insert(errors, x.err)
				end
			end
			if uncoupled < 2 then
				add(`the train uncoupled {uncoupled} times, not 2`)
			end
			for _, e in errors do
				add("split: " .. e)
			end
		end
		line =
			string.format("junction crossings %d, stops %d, %s", crossed, stops, Check.line(counts))
		-- how far each train's front was ahead of its front follower, in studs
		local fronts = {}
		for name, seen in M.fronts do
			table.insert(fronts, string.format("%s %.1f-%.1f", name, seen[1], seen[2]))
		end
		table.sort(fronts)
		if #fronts > 0 then
			line ..= "; fronts " .. table.concat(fronts, ", ")
		end
	end
	for _, c in checks do
		local okC, found, more = pcall(c.C.finish, c.state)
		if not okC then
			add(`{c.key}: its check raised: {tostring(found)}`)
		else
			for _, p in found do
				add(`{c.key}: {p}`)
			end
			if more then
				line ..= `; {c.key}: {more}`
			end
		end
	end
	if not keep then
		local okT, errT = pcall(Build.teardown, W)
		if not okT then
			add("taking the layout away failed: " .. tostring(errT))
		end
	end
	return problems, line, if M then M.records else nil
end

-- The tests function of runs, made from the layouts by key: options are layouts, the names
-- of the runs to make (default all); keep, to leave the last run's layout and trains in
-- the world; and records, a table that gets each run's records by its name, to look into
-- a failure. group is the name Helpers.test runs them by.
function Run.suite(LAYOUTS, RUNS, group: string)
	return function(T, options)
		options = options or {}
		local chosen = {}
		for _, r in RUNS do
			if options.layouts and not table.find(options.layouts, r.name) then
				continue
			elseif r.needs and not Content.Component.Get(r.needs) then
				T.skip(r.name, `it needs {r.needs}: load a world that requires its mod`)
			else
				table.insert(chosen, r)
			end
		end
		local need, seconds = 0, 0
		for _, r in chosen do
			need = math.max(need, bogies(LAYOUTS, r))
			seconds += r.seconds + OVERHEAD_SECONDS
		end
		local cars = Build.cars()
		if #cars < need then
			T.skip(
				"the test cars",
				`the layouts need {need} test cars and this world has {#cars}: load world `
					.. "tsm2_cars (br.World.Load tsm2_cars) and run them again"
			)
			return
		end
		if (options.timeout or 60) < seconds then
			T.check(
				"the time limit",
				false,
				`these runs take up to {seconds} s: run them with `
					.. `Helpers.test("{group}", \{ timeout = {seconds} })`
			)
			return
		end
		T.spawn(function()
			for i, r in chosen do
				local t0 = os.clock()
				local problems, line, records =
					run(LAYOUTS, r, cars, options.keep == true and i == #chosen)
				if type(options.records) == "table" then
					options.records[r.name] = records
				end
				print(string.format("[%s] %s in %.0f s: %s", group, r.name, os.clock() - t0, line))
				T.it(r.name, function()
					T.expect(table.concat(problems, "; ")).toBe("")
				end)
			end
		end)
	end
end

return Run
