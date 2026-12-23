--!nonstrict
-- Watches a layout run each tick and keeps the records check.luau counts: the mod's own
-- events (Trains.record), and what the watch sees itself from the Lua API and the gates,
-- independent of the mod's events:
--   shared, split_share   followers of two trains in one block (split_share: the two halves
--                         of a train that just split, which may share it)
--   collide               followers of two trains closer than 5 studs
--   still                 once a second per train standing still: the block it waits for,
--                         that block's holder, and idle (standing at its own station)
--   cars_expected         per train, its bogies, followers, and controllers as placed
--   halt, depart          a train standing a second or more near a station stop, and leaving
--   pass_stop             a train's front passing a stop at speed, and the stop its route
--                         ends at
--   seconds               a train's first controller's Seconds At Station, twice a second
--   platform_count        trains with a follower in each stop's block
--   pulse_count           the counts of the Cycle gates wired to each Station's pulses
--   platform              each Station gate's Heading count
--   monitor_error         an error in the watch itself

local Trains = require("../../api")
local Build = require("./build")

local Watch = {}

local FACE = { E = { 1, 0 }, N = { 0, 1 }, W = { -1, 0 }, S = { 0, -1 } }
local STILL = 0.3 -- studs per second
-- under this a train counts as halted: the speed under which the mod counts it as stopped
local HALT_SPEED = 0.1
local MOVING = 1
local HALT_SECONDS = 1
local WAIT_SECONDS = 2
local HALT_UNITS = 800 -- how far from a stop a halted front counts as at that station
local PASS_UNITS = 200 -- how far beside a stop a passing front counts as passing it
local SAMPLE_SECONDS = 0.5
local COLLIDE_UNITS = 50
-- seconds a split's halves may share a block before it counts as two trains in one
local YOUNG = 1.5

local function num(v): number?
	if type(v) == "number" then
		return v
	end
	local ok, r = pcall(integer.tonumber, v)
	return if ok then r else nil
end

-- The first readable field of c among names.
local function field(c, names)
	for _, n in names do
		local ok, v = pcall(function()
			return c[n]
		end)
		if ok and v ~= nil then
			return v
		end
	end
	return nil
end

-- The route hook: a train with a route takes the rail to the mount it names at a junction;
-- at a junction with lanes, a train takes the first lane whose Front block nobody holds.
local function hookFor(W)
	return function(trainId, mount, side, _count)
		local name = W.mountName[mount]
		if not name then
			return nil
		end
		local key, node = string.match(name, "^(%w+)%.(%w+)$")
		local L = W.layouts[key]
		if L.lanes and L.lanes[node] then
			for i, lane in L.lanes[node] do
				local b = Trains.blockOf(W.mounts[key .. "." .. lane], "Front")
				if b and not Trains.holderOf(b) then
					return i - 1
				end
			end
			return nil
		end
		local tn = nil
		for _, t in Trains.trains() do
			if t.id == trainId then
				tn = Build.nameOf(W, t)
			end
		end
		local car = tn and W.cars[tn]
		local want = car and car.route and car.route[node]
		if not want then
			return nil
		end
		-- branches count from the left: -Y heading +X, and +Y heading -X
		local target = W.mounts[key .. "." .. want]
		local D = mount.brick.position
		local others = {}
		for _, w in mount.outputWires do
			if w.output.name == (if side == 1 then "front" else "back") and w.target then
				local at = w.target.brick.position
				local ahead = if at.x < D.x then -1 else 1
				table.insert(others, { y = (at.y - D.y) * ahead, c = w.target })
			end
		end
		table.sort(others, function(a, b)
			return a.y < b.y
		end)
		for i, o in others do
			if o.c == target then
				return i - 1
			end
		end
		return nil
	end
end

-- Starts watching build W's layouts keys: turns the mod's event log and the route hook on.
-- Gives the watch, whose records list grows each tick until Watch.stop.
function Watch.start(W, keys: { string })
	local M = {
		W = W,
		records = {},
		running = true,
		state = {},
		still = {},
		stillAt = {},
		flag = {},
		splitShare = {},
		born = {},
		sampleAt = 0,
		expectSent = {},
		stops = {},
		stopOf = {}, -- a stop's rail mount -> the stop
		stationOf = {}, -- a stop's rail mount -> its station
		followers = {}, -- train id -> its follower count
		names = {}, -- train id -> its test train's name
		fronts = {}, -- test train's name -> { least, most } studs its front was ahead
	}
	local function emit(rec)
		rec.t = rec.t or os.clock()
		table.insert(M.records, rec)
	end
	M.emit = emit
	for _, key in keys do
		local L = W.layouts[key]
		local B = W.built[key]
		local faceOf = {}
		for _, n in L.nodes do
			faceOf[n[1]] = n[4]
		end
		for _, st in L.stations or {} do
			local c = B.m[st.node]
			if c then
				local p = c.brick.position
				M.stopOf[c] = key .. "." .. st.node
				M.stationOf[c] = st.name
				table.insert(M.stops, {
					name = st.name,
					stop = key .. "." .. st.node,
					c = c,
					x = p.x,
					y = p.y,
					limit = st.limit or 1,
					count = -1,
					gate = B.stations[st.node],
					reserved = -1,
					-- the way the mount's Front faces: the stop serves trains heading that way
					face = FACE[faceOf[st.node]],
					counters = B.counters[st.node],
					counts = {},
				})
			end
		end
	end
	Trains.record(true)
	Trains.setRouteHook(hookFor(W))
	local last = os.clock()
	M.task = task.spawn(function()
		while M.running do
			task.wait()
			local now = os.clock()
			local dt = now - last
			last = now
			for _, e in Trains.events() do
				table.insert(M.records, e)
			end
			local ok, err = pcall(Watch.tick, M, now, dt)
			if not ok then
				emit({ kind = "monitor_error", err = tostring(err) })
			end
		end
	end)
	return M
end

-- Stops the watch, the event log, and the route hook; takes the last events.
function Watch.stop(M)
	M.running = false
	for _, e in Trains.events() do
		table.insert(M.records, e)
	end
	Trains.record(false)
	Trains.setRouteHook(nil)
end

-- signal component -> the block it starts
local function signalBlocks()
	local out = {}
	for _, sg in Trains.signals() do
		if sg.block then
			out[sg.component] = sg.block
		end
	end
	return out
end

-- Two trains in one block, followers of two trains close together, and trains standing
-- still.
local function sample(M, trains, now: number, dt: number)
	local emit = M.emit
	local W = M.W
	local sigBlock = nil
	local inBlock, cur, fol = {}, {}, {}
	-- when each train id appeared (an id comes back when a split train splits again)
	local born = {}
	for _, t in trains do
		born[t.id] = M.born[t.id] or now
	end
	M.born = born
	for _, t in trains do
		M.followers[t.id] = #t.followers
		M.names[t.id] = M.names[t.id] or Build.nameOf(W, t)
		if t.managed then
			for _, f in t.followers do
				if f.block then
					local other = inBlock[f.block]
					if other and other ~= t.id then
						-- a train split off another starts out in the other's block: that
						-- sharing is no train entering an occupied block
						local young = now - born[t.id] < YOUNG or now - (born[other] or 0) < YOUNG
						local pair = math.min(other, t.id) .. ":" .. math.max(other, t.id)
						local key = "shared:" .. f.block .. ":" .. pair
						if young or M.splitShare[key] then
							M.splitShare[key] = true
							cur["split:" .. f.block .. ":" .. pair] =
								{ kind = "split_share", block = f.block, a = other, b = t.id }
						else
							cur[key] = { kind = "shared", block = f.block, a = other, b = t.id }
						end
					end
					inBlock[f.block] = t.id
				end
				if f.x then
					table.insert(fol, { t.id, f.x, f.y, f.z, f.scale or 1 })
				end
			end
			if t.speed < STILL then
				if now - (M.stillAt[t.id] or -math.huge) >= 1 then
					M.stillAt[t.id] = now
					local B = nil
					if t.signal then
						sigBlock = sigBlock or signalBlocks()
						B = sigBlock[t.signal]
					end
					local h = B and Trains.holderOf(B)
					emit({
						kind = "still",
						train = t.id,
						name = Build.nameOf(W, t) or "?",
						block = B,
						holder = if h ~= t.id then h else nil,
						idle = t.parked ~= nil and t.parked == t.station,
					})
				end
			else
				M.stillAt[t.id] = nil
			end
		end
	end
	for i = 1, #fol do
		local a = fol[i]
		for j = i + 1, #fol do
			local b = fol[j]
			if a[1] ~= b[1] then
				local d = math.sqrt((a[2] - b[2]) ^ 2 + (a[3] - b[3]) ^ 2 + (a[4] - b[4]) ^ 2)
				if d < COLLIDE_UNITS * math.min(a[5], b[5]) then
					cur["collide:" .. math.min(a[1], b[1]) .. ":" .. math.max(a[1], b[1])] =
						{ kind = "collide", a = a[1], b = b[1], d = d }
				end
			end
		end
	end
	-- a split's sharing lasts until the two trains are apart
	for k in M.splitShare do
		if not cur["split:" .. string.sub(k, 8)] then
			M.splitShare[k] = nil
		end
	end
	-- an episode counts once, from when it starts until it ends
	for k, rec in cur do
		if not M.flag[k] then
			emit(rec)
		end
	end
	M.flag = {}
	for k in cur do
		M.flag[k] = true
	end
	local _ = dt
end

-- Station stops: halts, departures, passes, Seconds At Station, platform counts, and the
-- Stations' pulse counts.
local function stations(M, trains, now: number, dt: number)
	local emit = M.emit
	local W = M.W
	local doSample = now >= M.sampleAt
	if doSample then
		M.sampleAt = now + SAMPLE_SECONDS
	end
	local inStop = {}
	for _, T in trains do
		local name = Build.nameOf(W, T)
		local car = name and W.cars[name]
		local S = M.state[T.id]
		if not S then
			S = { still = 0, dists = {} }
			M.state[T.id] = S
		end
		if car and not M.expectSent[name] then
			M.expectSent[name] = true
			emit({
				kind = "cars_expected",
				train = T.id,
				name = name,
				cars = car.cars,
				grids = #car.grids,
				followers = #car.followers,
				controllers = #car.controllers > 0,
				chained = #car.controllers,
			})
		end
		-- the direction of travel, from the followers' middle
		local cx, cy, n = 0, 0, 0
		for _, f in T.followers do
			if f.x then
				cx += f.x
				cy += f.y
				n += 1
			end
		end
		if n > 0 then
			cx, cy = cx / n, cy / n
			if S.cx then
				local dx, dy = cx - S.cx, cy - S.cy
				local d = math.sqrt(dx * dx + dy * dy)
				if d > 5 then
					S.dir = { dx / d, dy / d }
					S.cx, S.cy = cx, cy
				end
			else
				S.cx, S.cy = cx, cy
			end
		end
		local front = nil
		if S.dir then
			local best = -math.huge
			for _, f in T.followers do
				if f.x then
					local s = f.x * S.dir[1] + f.y * S.dir[2]
					if s > best then
						best, front = s, f
					end
				end
			end
		end
		for _, f in T.followers do
			if f.block then
				inStop[f.block] = inStop[f.block] or {}
				inStop[f.block][T.id] = true
			end
		end
		local ctl = car and car.controllers[1]
		local heading = ctl and field(ctl, { "Station" })
		heading = if type(heading) == "string" then heading else nil
		if heading ~= S.heading then
			S.heading = heading
			if heading then
				emit({ kind = "heading", train = T.id, station = heading, source = "monitor" })
			end
		end
		-- how far the train's front is ahead of its front follower, in units, and the least
		-- and most seen of it while moving
		local reach = (T.front or 0) * 10
		if name and T.front and T.speed > MOVING then
			local seen = M.fronts[name]
			if seen then
				seen[1], seen[2] = math.min(seen[1], T.front), math.max(seen[2], T.front)
			else
				M.fronts[name] = { T.front, T.front }
			end
		end
		-- passing a stop: the front's distance along the travel direction changes sign
		if front and S.dir then
			for i, st in M.stops do
				local ax, ay = front.x - st.x, front.y - st.y
				local along = ax * S.dir[1] + ay * S.dir[2] + reach
				local beside = math.abs(ax * S.dir[2] - ay * S.dir[1])
				local before = S.dists[i]
				S.dists[i] = along
				if before and before < 0 and along >= 0 and beside < PASS_UNITS and T.speed > 3 then
					emit({
						kind = "pass_stop",
						train = T.id,
						station = st.name,
						stop = st.stop,
						speed = T.speed,
						heading = heading or "",
						-- "full": every stop of its station was taken, so it passes
						route = T.route,
						-- the mod drives the train past it: it got the station too late to stop
						-- there at its braking rate
						passing = T.passing ~= nil and T.passing == st.c,
						-- the stop its route ends at ("" with no route)
						routedTo = if T.routedTo then M.stopOf[T.routedTo] or "?" else "",
						routedStation = T.routedTo and M.stationOf[T.routedTo] or nil,
						-- heading against the stop's Front, which it must pass
						wrong = st.face[1] * S.dir[1] + st.face[2] * S.dir[2] < 0,
					})
				end
			end
		end
		if T.speed < HALT_SPEED then
			S.still += dt
		elseif T.speed > MOVING then
			if S.halt then
				emit({
					kind = "depart",
					train = T.id,
					station = S.halt.name,
					stop = S.halt.stop,
					seconds = now - S.halt.since,
				})
				S.halt = nil
			end
			S.wait = nil
			S.still = 0
		end
		if S.still >= HALT_SECONDS and not S.halt and not S.wait and front then
			local best, bd = nil, HALT_UNITS
			for _, st in M.stops do
				local d = math.sqrt((front.x - st.x) ^ 2 + (front.y - st.y) ^ 2)
				if d < bd then
					best, bd = st, d
				end
			end
			if best and (heading == nil or heading == best.name) then
				local along = (front.x - best.x) * S.dir[1] + (front.y - best.y) * S.dir[2] + reach
				local f = best.face
				S.halt = { name = best.name, stop = best.stop, since = now - S.still }
				emit({
					kind = "halt",
					train = T.id,
					name = name or "?",
					station = best.name,
					stop = best.stop,
					dist = along / 10,
					since = now - S.still,
					heading = heading or "",
					-- stopped heading against the stop's Front: a stop it must pass
					wrong = f[1] * S.dir[1] + f[2] * S.dir[2] < 0,
					-- what the mod stops it for ("block" at a signal, "stop" at its stop)
					limit = T.limit,
				})
			end
		end
		if S.still >= WAIT_SECONDS and not S.halt and not S.wait then
			S.wait = now - S.still
		end
		if doSample and ctl then
			local v = num(field(ctl, { "SecondsAtStation" }))
			if v then
				emit({ kind = "seconds", train = T.id, value = v })
			end
		end
	end
	for _, st in M.stops do
		local n = 0
		for _ in inStop[Trains.blockOf(st.c, "Back") or -1] or {} do
			n += 1
		end
		if n ~= st.count then
			st.count = n
			emit({
				kind = "platform_count",
				station = st.name,
				stop = st.stop,
				trains = n,
				limit = st.limit,
			})
		end
		-- the Station's Arrived and Departed pulses, as the counters wired to them count them
		for port, k in st.counters or {} do
			local v = num(field(k, { "output", "Output" }))
			if v and v ~= st.counts[port] then
				st.counts[port] = v
				emit({
					kind = "pulse_count",
					stop = st.stop,
					station = st.name,
					port = port,
					value = v,
				})
			end
		end
		local h = st.gate and num(field(st.gate, { "Heading" }))
		if h and h ~= st.reserved then
			st.reserved = h
			emit({ kind = "platform", stop = st.stop, reserved = h })
		end
	end
end

function Watch.tick(M, now: number, dt: number)
	local trains = Trains.trains()
	sample(M, trains, now, dt)
	if #M.stops > 0 then
		stations(M, trains, now, dt)
	end
end

return Watch
