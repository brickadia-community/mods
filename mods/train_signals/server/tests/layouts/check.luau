--!nonstrict
-- The counts of a layout run, from the records watch.luau keeps: the mod's events and the
-- watch's own. Check.counts gives every count; Check.crossings and Check.stops the progress
-- a run waits for.

local Check = {}

-- a deadlock: a cycle of trains each waiting for a block the next holds, this long
local DEADLOCK_S = 10
-- samples of a train standing still further apart than this start a new stand
local STILL_GAP_S = 2.5
-- pass records of one train at one junction this far apart are two passages
local PASSAGE_GAP_S = 15
-- the measured speed ramp: windows this long, and how near a mount crossing they may be
local RAMP_WINDOW = 2
local RAMP_CROSS = 0.5
-- how far a train's lag under its command may stray from its usual lag, either way, before
-- a speeding-up window judges it at that bound instead (the mod's rampLagStuds)
local RAMP_LAG_STUDS = 0.75
-- station stops: studs a front may stop from its stop, seconds Seconds At Station may be
-- off, and seconds a pulse may come before or after its stop
local STOP_TOLERANCE = 10
local SECONDS_TOLERANCE = 1.5
local SLACK = 2

local function byTime(a, b)
	return (a.t or 0) < (b.t or 0)
end

local function count(recs, kind: string): number
	local n = 0
	for _, r in recs do
		if r.kind == kind then
			n += 1
		end
	end
	return n
end

local function ofKind(recs, kind: string)
	local out = {}
	for _, r in recs do
		if r.kind == kind then
			table.insert(out, r)
		end
	end
	return out
end

-- Junction crossings: every follower of a train past a junction counts once per train.
-- followers is train id -> its follower count.
function Check.crossings(recs, followers): number
	local per = {}
	for _, r in recs do
		if r.kind == "cross" then
			local k = r.train .. ":" .. r.mount
			per[k] = (per[k] or 0) + 1
		end
	end
	local n = 0
	for k, c in per do
		local id = tonumber(string.match(k, "^(%d+):"))
		n += c // math.max(1, followers[id] or 1)
	end
	return n
end

-- Deadlocks: cycles in the wait-for graph of the still samples (A waits for a block B
-- holds, B for one A holds, and so on) lasting DEADLOCK_S or more, once per episode.
local function deadlocks(sorted): number
	local last = {}
	local since = {}
	local counted = {}
	local episodes = 0
	for _, r in sorted do
		if r.kind ~= "still" then
			continue
		end
		last[r.train] = r
		local edge = {}
		for id, x in last do
			if r.t - x.t <= STILL_GAP_S and x.holder ~= nil then
				edge[id] = x.holder
			end
		end
		local inCycle = {}
		for start in edge do
			local path, seen = {}, {}
			local at = start
			while edge[at] ~= nil and not seen[at] do
				seen[at] = true
				table.insert(path, at)
				at = edge[at]
			end
			if at == start then
				for _, id in path do
					inCycle[id] = true
				end
			end
		end
		local ids = {}
		for id in inCycle do
			table.insert(ids, id)
		end
		table.sort(ids)
		local key = table.concat(ids, ",")
		for k in since do
			if k ~= key then
				since[k] = nil
			end
		end
		if key ~= "" then
			since[key] = since[key] or r.t
			local ep = key .. "@" .. since[key]
			if r.t - since[key] >= DEADLOCK_S and not counted[ep] then
				counted[ep] = true
				episodes += 1
			end
		end
	end
	return episodes
end

-- Stalls: a train that doesn't move for stallSeconds while it has somewhere to go (it isn't
-- standing at its own station). A train waiting long in a queue is neither this nor a
-- deadlock unless it waits that long. Time while a test turns every signal red doesn't
-- count, since then no train has anywhere to go.
local function stalls(sorted, stallSeconds: number): number
	local run = {}
	local stalled = {}
	local n = 0
	local redSince = nil
	for _, r in sorted do
		if r.kind == "chaos" and r.action == "all_red" then
			if r.on and not redSince then
				redSince = r.t
			elseif not r.on and redSince then
				for _, cur in run do
					cur.paused += r.t - math.max(redSince, cur.from)
				end
				redSince = nil
			end
			continue
		end
		if r.kind ~= "still" then
			continue
		end
		local cur = run[r.train]
		if r.idle then
			run[r.train] = nil
		elseif not cur or r.t - cur.last > STILL_GAP_S then
			run[r.train] = { from = r.t, last = r.t, paused = 0 }
		else
			cur.last = r.t
			local k = r.train .. "@" .. cur.from
			if not redSince and r.t - cur.from - cur.paused >= stallSeconds and not stalled[k] then
				stalled[k] = true
				n += 1
			end
		end
	end
	return n
end

-- Locked branches taken otherwise: a follower left a locked junction on another rail than
-- the lock's.
local function mispredicts(recs): number
	local n = 0
	for _, r in recs do
		if r.kind == "pass" and r.locked and r.expected ~= nil and r.expected ~= r.rail then
			n += 1
		end
	end
	return n
end

-- Splits: a train's followers taking more than one rail out of a junction in one passage.
-- A passage is the train's passes at one junction side, closing once every follower has
-- passed or after a pause; the order its followers pass in doesn't matter.
local function splits(sorted, followers): number
	local open = {}
	local n = 0
	for _, r in sorted do
		if r.kind ~= "pass" then
			continue
		end
		local k = r.train .. ":" .. r.mount .. ":" .. r.side
		local p = open[k]
		local size = math.max(1, followers[r.train] or 1)
		if not p or r.t - p.last > PASSAGE_GAP_S or p.n >= size then
			p = { rails = {}, n = 0, split = false }
			open[k] = p
		end
		p.n += 1
		p.last = r.t
		p.rails[r.rail] = true
		local kinds = 0
		for _ in p.rails do
			kinds += 1
		end
		if kinds > 1 and not p.split then
			p.split = true
			n += 1
		end
	end
	return n
end

-- The speed a window judges in speed record r. Speeding up (up): the measured speed, kept
-- within RAMP_LAG_STUDS of the command (ramp) less the train's usual lag, and never over
-- the command. A mount kick or a curve can leave a train further under its command than
-- that, and its followers then close the gap at the game's own rate, past its usual lag
-- and at times over the command, while the command rises within the train's rate.
-- Slowing: the measured speed, never under the command, where the rails slow it. The mod
-- commanded none of that.
local function judgedSpeed(r, up: boolean): number
	if type(r.ramp) ~= "number" then
		return r.v
	end
	if not up then
		return math.max(r.v, r.ramp)
	end
	local usual = if type(r.usualLag) == "number" then r.usualLag else 0.8 * r.a
	local low = r.ramp - usual - RAMP_LAG_STUDS
	local high = math.min(r.ramp, r.ramp - usual + RAMP_LAG_STUDS)
	return math.clamp(r.v, math.min(low, high), math.max(high, 0))
end

-- Measured speed ramp windows: the least-squares slope of a train's measured speed over
-- each window of RAMP_WINDOW seconds, faster than its own acceleration or braking rate
-- (a and d in its speed records) allows, with a 10% margin, while the mod's command pushed
-- that way. A window whose measured speed changes too fast is judged again on judgedSpeed,
-- and counts only if that changes too fast as well. A run of windows over the rate counts
-- once. Left out: windows from a split or a coupling (ramp_settle) or an emergency clamp,
-- and windows within RAMP_CROSS seconds of one of the train's followers crossing a mount,
-- where the rails kick the speed.
local function rampWindows(sorted, names): (number, string?)
	local speeds, settles, crosses = {}, {}, {}
	local function push(m, k, v)
		m[k] = m[k] or {}
		table.insert(m[k], v)
	end
	for _, r in sorted do
		if r.kind == "speed" and type(r.v) == "number" and type(r.a) == "number" then
			push(speeds, r.train, r)
		elseif r.kind == "ramp_settle" or r.kind == "ramp_clamped" then
			push(settles, r.train, r.t)
		elseif r.kind == "mount_pass" then
			-- when the follower crossed: the poll that saw it found it past studs beyond
			local back = if type(r.past) == "number" and (r.v or 0) > 0.5
				then math.min(1, r.past / r.v)
				else 0
			push(crosses, r.train, r.t - back)
		end
	end
	local function anyIn(list, lo: number, hi: number): boolean
		for _, t in list or {} do
			if t >= lo and t <= hi then
				return true
			end
		end
		return false
	end
	local jumps = 0
	local first = if sorted[1] then sorted[1].t else 0
	local where = {}
	for train, list in speeds do
		local settled = settles[train] or {}
		local crossed = crosses[train] or {}
		local j = 1
		local inRun = false
		for i = 1, #list do
			while j <= #list and list[j].t - list[i].t <= RAMP_WINDOW + 0.1 do
				j += 1
			end
			local n = j - i
			local t0, t1 = list[i].t, list[j - 1].t
			if n < 4 or t1 - t0 < RAMP_WINDOW * 0.7 then
				continue
			end
			if anyIn(settled, t0 - 1, t1) or anyIn(crossed, t0 - RAMP_CROSS, t1 + RAMP_CROSS) then
				inRun = false
				continue
			end
			local mt, mv, cmd = 0, 0, 0
			local up, down = 0, 0
			for x = i, j - 1 do
				local r = list[x]
				mt += r.t
				mv += r.v
				cmd += r.ramp or math.huge
				up = math.max(up, r.a)
				down = math.max(down, r.d or 0)
			end
			mt, mv, cmd = mt / n, mv / n, cmd / n
			local num, den = 0, 0
			for x = i, j - 1 do
				local r = list[x]
				num += (r.t - mt) * (r.v - mv)
				den += (r.t - mt) ^ 2
			end
			local slope = num / den
			if slope > up * 1.1 or slope < -down * 1.1 then
				local rising = slope > 0
				local mj = 0
				for x = i, j - 1 do
					mj += judgedSpeed(list[x], rising)
				end
				mj /= n
				num = 0
				for x = i, j - 1 do
					local r = list[x]
					num += (r.t - mt) * (judgedSpeed(r, rising) - mj)
				end
				slope = num / den
			end
			local bad = (slope > up * 1.1 and cmd > mv) or (slope < -down * 1.1 and cmd < mv)
			if bad and not inRun then
				jumps += 1
				if #where < 3 then
					table.insert(
						where,
						string.format(
							"%s %.1f at %.0f s",
							names[train] or "#" .. train,
							slope,
							t0 - first
						)
					)
				end
			end
			inRun = bad
		end
	end
	return jumps, if #where > 0 then table.concat(where, ", ") else nil
end

-- Station stops --------------------------------------------------------------------------

-- The windows a train stood at a station it was heading for: { train, station, stop,
-- start, finish, left, halt }, where left is when the mod let it leave (its leave record),
-- a moment before it moves. A halt the train wasn't heading for is a wait, not a stop.
local function stationStops(sorted)
	local stops, open = {}, {}
	for _, r in sorted do
		if r.kind == "halt" then
			if r.heading ~= "" and r.station and r.heading ~= r.station then
				continue
			end
			local s = {
				train = r.train,
				station = r.station,
				stop = r.stop,
				start = r.since or r.t,
				finish = math.huge,
				left = math.huge,
				halt = r,
			}
			table.insert(stops, s)
			open[r.train] = s
		elseif r.kind == "leave" then
			local s = open[r.train]
			if s and r.t >= s.start then
				s.left = math.min(s.left, r.t)
			end
		elseif r.kind == "depart" then
			local s = open[r.train]
			if s then
				s.finish = r.t
				open[r.train] = nil
			end
		end
	end
	return stops
end
Check.stationStops = stationStops

-- Whether the mod drove the train of pass_stop record p past its station rightly: it
-- decided to (a stop_pass record in the minute before) while going faster than it could
-- stop from at its braking rate.
local function plannedPass(sorted, p): boolean
	if not p.passing then
		return false
	end
	for _, r in sorted do
		if
			r.kind == "stop_pass"
			and r.train == p.train
			and r.station == p.station
			and r.t <= p.t
			and r.t >= p.t - 60
			and r.speed > r.allowed
		then
			return true
		end
	end
	return false
end
Check.plannedPass = plannedPass

-- seconds after a train passed one platform of a Station in which it still counts as passing
-- that Station
local PASSING_SECONDS = 30

-- Whether the train of pass_stop record p passed a platform it isn't routed to (p.routedTo,
-- "" when it has no route) at a Station it was already passing: its route leads past this
-- platform to another of the Station's (p.routedStation), or in the seconds before it
-- passed another of the Station's platforms, or the mod decided to drive it past the
-- Station. A pass the mod planned, so no miss.
local function passingOn(sorted, p): boolean
	if p.routedTo == nil or p.routedTo == p.stop then
		return false
	end
	if p.routedTo ~= "" and p.routedStation == p.station then
		return true
	end
	for _, r in sorted do
		if
			r.train == p.train
			and r.station == p.station
			and r.t < p.t
			and r.t >= p.t - PASSING_SECONDS
			and ((r.kind == "pass_stop" and r.stop ~= p.stop) or r.kind == "stop_pass")
		then
			return true
		end
	end
	return false
end
Check.passingOn = passingOn

-- Stops too far from their mark, stops against a stop's Front (a wait at a signal there is
-- no stop), and trains heading for a station that ran past its stop at speed, but for one
-- whose station's stops were all taken, one the mod drove past it because it couldn't
-- brake for it, and a platform it isn't routed to at a Station it was already passing.
local function stopMisses(sorted, stops): number
	local n = 0
	for _, s in stops do
		if s.halt.wrong then
			if s.halt.limit == nil or s.halt.limit == "stop" then
				n += 1
			end
		elseif type(s.halt.dist) == "number" and math.abs(s.halt.dist) > STOP_TOLERANCE then
			n += 1
		end
	end
	local halts = ofKind(sorted, "halt")
	for _, p in sorted do
		if p.kind ~= "pass_stop" or p.heading == "" or p.heading ~= p.station then
			continue
		end
		if p.route == "full" or p.wrong or (p.speed or 0) <= 3 then
			continue
		end
		if plannedPass(sorted, p) or passingOn(sorted, p) then
			continue
		end
		local stopped = false
		for _, h in halts do
			if h.train == p.train and h.stop == p.stop and h.t >= p.t and h.t <= p.t + 10 then
				stopped = true
			end
		end
		if not stopped then
			n += 1
		end
	end
	return n
end

-- Seconds At Station off: within a stop, more than SECONDS_TOLERANCE from the time since
-- the train arrived, or going down; between stops, not 0. Each stop and each gap between
-- stops counts once.
local function secondsErrors(sorted, stops): number
	local samples = ofKind(sorted, "seconds")
	local arrives = ofKind(sorted, "arrive")
	local trains = {}
	for _, s in samples do
		trains[s.train] = true
	end
	local errors = 0
	for train in trains do
		local windows = {}
		for _, w in stops do
			if w.train == train then
				table.insert(windows, w)
			end
		end
		local bad, gapBad = {}, {}
		local prev = nil
		for _, s in samples do
			if s.train ~= train then
				continue
			end
			local wi = nil
			for i, w in windows do
				if s.t >= w.start + SLACK and s.t <= math.min(w.finish, w.left) - 0.25 then
					wi = i
					break
				end
			end
			if wi then
				local w = windows[wi]
				local from = w.start
				for _, a in arrives do
					if a.train == train and a.t >= w.start - SLACK and a.t <= w.halt.t + SLACK then
						from = a.t
						break
					end
				end
				local off = math.abs(s.value - (s.t - from)) > SECONDS_TOLERANCE
				local down = prev and prev.wi == wi and s.value < prev.value - 1e-6
				if off or down then
					bad[wi] = true
				end
				prev = { wi = wi, value = s.value }
				continue
			end
			prev = nil
			local inSlack = false
			for _, w in windows do
				if s.t >= w.start - SLACK and s.t <= w.finish + SLACK then
					inSlack = true
				end
			end
			if inSlack then
				continue
			end
			-- a stop the run ends in: the train arrived, and its halt isn't seen yet
			local arrived = nil
			for _, a in arrives do
				if a.train == train and a.t <= s.t then
					arrived = a
				end
			end
			local pending = false
			if arrived then
				pending = true
				for _, w in windows do
					if w.start >= arrived.t - SLACK then
						pending = false
					end
				end
			end
			if not pending and math.abs(s.value) > 1e-6 then
				local gap = 0
				for _, w in windows do
					if w.finish < s.t then
						gap += 1
					end
				end
				gapBad[gap] = true
			end
		end
		for _ in bad do
			errors += 1
		end
		for _ in gapBad do
			errors += 1
		end
	end
	return errors
end

-- Matches pulses to stops: take(pred, want) claims the unclaimed pulses pred accepts and
-- counts how far their number is from want. Unclaimed pulses at the end count too, but for
-- ones the run ends in.
local function matcher(list, last: number)
	local used = {}
	local errors = 0
	local m = {}
	function m.take(pred, want: number)
		local hits = 0
		for i, p in list do
			if not used[i] and pred(p) then
				used[i] = true
				hits += 1
			end
		end
		errors += math.abs(hits - want)
	end
	function m.finish(): number
		for i, p in list do
			if not used[i] and p.t < last - SLACK - 1 then
				errors += 1
			end
		end
		return errors
	end
	return m
end

local function lastTime(recs): number
	local t = -math.huge
	for _, r in recs do
		t = math.max(t, r.t or -math.huge)
	end
	return t
end

-- Arrived and Departed pulses the mod logs: per stop, one Station Arrived, one Departed as
-- the mod lets the train go, and one controller Arrived and Departed for a train with a
-- Train Controller. Nil with none logged.
local function pulseErrors(sorted, stops): number?
	local pulses = ofKind(sorted, "pulse")
	if #pulses == 0 then
		return nil
	end
	local hasController = {}
	for _, e in ofKind(sorted, "cars_expected") do
		hasController[e.train] = e.controllers == true
	end
	local m = matcher(pulses, lastTime(sorted))
	for _, s in stops do
		local lo, hi = s.start - SLACK, s.finish
		local function at(p): boolean
			return p.train == s.train and (p.station == nil or p.station == s.station)
		end
		m.take(function(p)
			return p.gate == "station" and p.port == "Arrived" and at(p) and p.t >= lo and p.t <= hi
		end, 1)
		m.take(function(p)
			return p.gate == "controller"
				and p.port == "Arrived"
				and at(p)
				and p.t >= lo
				and p.t <= hi
		end, if hasController[s.train] then 1 else 0)
		local left = s.finish < math.huge
		local go = if s.left < math.huge then s.left else s.finish
		for _, gate in { "station", "controller" } do
			local want = if gate == "station" or hasController[s.train] then 1 else 0
			m.take(function(p)
				return p.gate == gate
					and p.port == "Departed"
					and at(p)
					and left
					and p.t >= go - SLACK
					and p.t <= go + SLACK
			end, if left then want else 0)
		end
	end
	return m.finish()
end

-- Arrived and Departed pulses as the Cycle gates wired to each Station counted them: every
-- stop needs one Arrived count while the train arrives and one Departed count as it leaves,
-- and every count needs a stop. Nil when no counters were read.
local function counterErrors(sorted, stops): number?
	local counts = ofKind(sorted, "pulse_count")
	if #counts == 0 then
		return nil
	end
	local prev = {}
	local ticks = {}
	for _, r in counts do
		local k = r.stop .. "|" .. r.port
		local before = prev[k]
		prev[k] = r.value
		if before then
			for _ = 1, r.value - before do
				table.insert(ticks, { stop = r.stop, port = r.port, t = r.t })
			end
		end
	end
	local m = matcher(ticks, lastTime(sorted))
	for _, s in stops do
		m.take(function(p)
			return p.stop == s.stop
				and p.port == "Arrived"
				and p.t >= s.start - SLACK
				and p.t <= s.finish
		end, 1)
		local left = s.finish < math.huge
		local go = if s.left < math.huge then s.left else s.finish
		m.take(function(p)
			return p.stop == s.stop
				and p.port == "Departed"
				and left
				and p.t >= go - SLACK
				and p.t <= s.finish + SLACK
		end, if left then 1 else 0)
	end
	return m.finish()
end

-- Platforms over their train limit, once per episode; a limit below 0 is none.
local function platformsOver(sorted): number
	local over = {}
	local n = 0
	for _, r in sorted do
		if r.kind == "platform_count" then
			local now = r.limit >= 0 and r.trains > r.limit
			if now and not over[r.stop] then
				n += 1
			end
			over[r.stop] = now
		end
	end
	return n
end

-- How many stops each station lack of minStops, and each train too with perTrain.
local function stopsShort(sorted, stops, minStops: number, perTrain: boolean): number
	local trains, stations = {}, {}
	for _, r in sorted do
		if r.kind == "cars_expected" then
			trains[r.train] = 0
		elseif r.kind == "platform_count" then
			stations[r.station] = 0
		end
	end
	for _, s in stops do
		trains[s.train] = (trains[s.train] or 0) + 1
		stations[s.station] = (stations[s.station] or 0) + 1
	end
	local short = 0
	for _, n in if perTrain then trains else {} do
		short += math.max(0, minStops - n)
	end
	for _, n in stations do
		short += math.max(0, minStops - n)
	end
	return short
end

-- How many stops each station lack of minStops, and each train too with perTrain.
-- studs per second from which a train the mod says arrived counts as still moving
local MOVING_ARRIVAL = 0.3

-- Arrivals the mod logged while the train was still moving.
local function movingArrivals(recs): number
	local n = 0
	for _, r in recs do
		if r.kind == "arrive" and (r.v or 0) >= MOVING_ARRIVAL then
			n += 1
		end
	end
	return n
end
Check.movingArrivals = movingArrivals

function Check.short(recs, minStops: number, perTrain: boolean): number
	local sorted = table.clone(recs)
	table.sort(sorted, byTime)
	return stopsShort(sorted, stationStops(sorted), minStops, perTrain)
end

-- Every count of a run, as { { name, value } } in a fixed order. options: followers (train id
-- -> follower count), names (train id -> name), stall (seconds), stations (whether the
-- layouts have any), minStops, and trainStops (false: only each station needs minStops).
-- An entry may have a third field, where the count came from.
function Check.counts(recs, options)
	local sorted = table.clone(recs)
	table.sort(sorted, byTime)
	local followers = options.followers
	local out = {
		{ "collisions", count(sorted, "collide") },
		{ "two trains in one block", count(sorted, "shared") },
		{ "red signals run", count(sorted, "enter_unheld") },
		{ "deadlocks", deadlocks(sorted) },
		{ "stalls", stalls(sorted, options.stall) },
		{ "splits", splits(sorted, followers) },
		{ "locked branches taken otherwise", mispredicts(sorted) },
		{ "forced stops", count(sorted, "forced_stop") },
		{ "arrivals while moving", movingArrivals(sorted) },
		{ "measured speed ramp windows", rampWindows(sorted, options.names or {}) },
		{ "watch errors", count(sorted, "monitor_error") },
		{ "poll errors", count(sorted, "poll_error") + count(sorted, "train_error") },
	}
	if options.stations then
		local stops = stationStops(sorted)
		table.insert(out, { "station stop misses", stopMisses(sorted, stops) })
		table.insert(out, { "Seconds At Station errors", secondsErrors(sorted, stops) })
		-- stops with no pulses or counts at all are errors, one each
		table.insert(
			out,
			{ "Arrived and Departed pulse errors", pulseErrors(sorted, stops) or #stops }
		)
		table.insert(
			out,
			{ "Arrived and Departed counter errors", counterErrors(sorted, stops) or #stops }
		)
		table.insert(out, { "platforms over their limit", platformsOver(sorted) })
		table.insert(out, {
			"stops short",
			stopsShort(sorted, stops, options.minStops or 1, options.trainStops ~= false),
		})
	end
	return out
end

-- Every count as one line, for the log.
function Check.line(counts): string
	local parts = {}
	for _, c in counts do
		table.insert(parts, c[1] .. " " .. tostring(c[2]))
	end
	return table.concat(parts, ", ")
end

return Check
