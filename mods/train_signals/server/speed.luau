--!nonstrict
-- Train speed: the speed limits the mod gives a train's followers and powered mounts, and
-- the ramp a train's speed follows toward the speed it may run at.
--
-- Motor and rigid followers get a lower Speed, servos a lower Top Speed, and trains of
-- free followers alone have their grids' velocity scaled. The speed a player or logic gate
-- gives a follower is kept and comes back when the limit lifts.
--
-- A world saved while the mod slows a train keeps the lower speed on its followers, and the
-- game keeps no other copy of it. So the train's head Train Controller holds the own speed
-- of each follower and powered mount the mod has slowed, in its hidden OwnSpeeds field,
-- which is saved with the world; once the world loads again, the mod puts those speeds back
-- (Speed.ownText and Speed.restoreOwn). A train with no Train Controller has nowhere to
-- keep them.

local Helpers = require("@lib_helpers/server/api")
local Util = require("./util")

local Speed = {}

local field, write = Util.field, Util.write
local FRONT = 1
-- a cap with no limit
local HUGE = 1e9
Speed.HUGE = HUGE

local SPEED_FIELD = { motor = "speed", rigid = "speed", servo = "topSpeed" }
Speed.SPEED_FIELD = SPEED_FIELD

-- follower component -> { top, written, canDecrease, braking }: the speed a player gave a
-- follower, and what the mod last wrote. Kept across reloads, as the trains are.
local tops = Helpers.keep("train_signals:tops", function()
	return setmetatable({}, { __mode = "k" })
end)
Speed.tops = tops

-- bumped when the mod starts or stops slowing a follower or powered mount, or the speed it
-- keeps for one changes: the controllers' OwnSpeeds are written again then
local ownVersion = 0
function Speed.ownVersion(): number
	return ownVersion
end

-- Gives follower F at most cap studs per second (HUGE: no limit). Returns the speed it
-- was given, as a size.
function Speed.limitFollower(F, cap: number): number?
	local name = SPEED_FIELD[F.kind]
	if not name then
		return nil
	end
	local c = F.c
	local rec = tops[c]
	local cur = field(c, name)
	if type(cur) ~= "number" then
		return nil
	end
	if not rec then
		rec = { top = cur, written = nil, canDecrease = field(c, "canDecreaseSpeed") }
		tops[c] = rec
	elseif rec.written ~= nil and math.abs(cur - rec.written) > 1e-3 then
		-- a player, a wire, or a script changed it: that is the new speed to keep
		rec.top = cur
		rec.written = nil
	end
	local top = rec.top
	local want
	if F.kind == "servo" then
		local limitless = top <= 0
		if cap >= HUGE or (not limitless and cap >= top) then
			want = top
		else
			want = math.max(cap, 0.01)
		end
	elseif top == 0 and F.kind == "motor" then
		-- under an engine, Speed 0 drives at the engine's Drive Speed: a limit is written
		-- as a speed, never as 0, and 0 goes back when the limit lifts
		want = if cap >= HUGE then 0 else math.max(cap, 0.01)
	else
		local mag = math.abs(top)
		if cap >= mag then
			want = top
		else
			want = if top < 0 then -cap else cap
		end
	end
	if want ~= cur then
		write(c, name, want)
	end
	rec.written = want
	local lowered = want ~= top
	if lowered ~= (rec.lowered == true) or (lowered and rec.kept ~= top) then
		rec.lowered = lowered
		rec.kept = top
		ownVersion += 1
	end
	if F.kind == "motor" then
		-- a motor that may not lower its speed can't brake: it may while limited, and gets
		-- its own setting back once the limit lifts. Read only when that changes.
		local braking = want ~= top
		if braking ~= rec.braking then
			rec.braking = braking
			if braking then
				if field(c, "canDecreaseSpeed") == false then
					write(c, "canDecreaseSpeed", true)
				end
			elseif rec.canDecrease == false and field(c, "canDecreaseSpeed") ~= false then
				write(c, "canDecreaseSpeed", false)
			end
		end
	end
	return math.abs(want)
end

-- Follower F's own Speed (Top Speed on a servo): the one a player, a wire, or a script
-- gave it, not the lower one the mod wrote. Nil for a follower with none.
function Speed.ownSpeed(F): number?
	local name = SPEED_FIELD[F.kind]
	if not name then
		return nil
	end
	local cur = field(F.c, name)
	if type(cur) ~= "number" then
		return nil
	end
	local rec = tops[F.c]
	if rec and rec.written ~= nil and math.abs(cur - rec.written) <= 1e-3 then
		return rec.top
	end
	return cur
end

-- Drives follower F backward at speed, for a train backing up to its Station: the way its
-- own speed doesn't go. Returns false for a follower that can't be driven backward (a
-- servo, or a motor at Speed 0, which drives at its engine's speed).
function Speed.backFollower(F, speed: number): boolean
	local name = SPEED_FIELD[F.kind]
	if F.kind ~= "motor" and F.kind ~= "rigid" then
		return false
	end
	if Speed.limitFollower(F, speed) == nil then
		return false
	end
	local rec = tops[F.c]
	if not rec or rec.top == 0 then
		return false
	end
	local want = if rec.top < 0 then speed else -speed
	if field(F.c, name) ~= want then
		write(F.c, name, want)
	end
	rec.written = want
	return true
end

function Speed.restoreFollower(F)
	local rec = tops[F.c]
	if rec and rec.written ~= nil then
		Speed.limitFollower(F, HUGE)
		tops[F.c] = nil
	end
end

-- powered mount component -> the train limiting it
local poweredBy = setmetatable({}, { __mode = "k" })

-- Limits the powered mounts under train T's followers on network n to cap, and puts back
-- the ones it has left. Powered rails drive followers on their own.
function Speed.limitPowered(T, n, cap: number)
	local powered = {}
	for _, F in T.followers do
		local L = F.link
		if L and F.net == n then
			if L.as == FRONT and L.a.powered and L.a.c.alive then
				powered[L.a.c] = true
			end
			if L.bs == FRONT and L.b.powered and L.b.c.alive then
				powered[L.b.c] = true
			end
		end
	end
	for c in powered do
		poweredBy[c] = T
		Speed.limitFollower({ c = c, kind = "motor" }, cap)
	end
	for c in T.powered or {} do
		if not powered[c] and poweredBy[c] == T then
			poweredBy[c] = nil
			if c.alive then
				Speed.restoreFollower({ c = c, kind = "motor" })
			end
		end
	end
	T.powered = powered
end

-- Puts back the speeds of the powered mounts train T limits.
function Speed.releasePowered(T)
	for c in T.powered or {} do
		if poweredBy[c] == T then
			poweredBy[c] = nil
			if c.alive then
				Speed.restoreFollower({ c = c, kind = "motor" })
			end
		end
	end
	T.powered = nil
end

-- Saved own speeds ----------------------------------------------------------------------
-- OwnSpeeds holds one entry per slowed follower or powered mount, separated by ";": its
-- kind (m, r, or s for motor, rigid, or servo followers, p for powered mounts), its place
-- on its own grid (for a powered mount, its place in the world), where it sat seen from the
-- head controller's grid, its own speed, and whether its Can Decrease Speed was off (1) or
-- not (0). Places are whole grid units.

local KIND_LETTER = { motor = "m", rigid = "r", servo = "s" }
local LETTERS = { m = true, r = true, s = true, p = true }
-- grid units within which an entry's place from the controller picks a follower, and a
-- powered mount's place in the world
local MATCH_UNITS = 400
local MOUNT_UNITS = 5

local ZERO = Vector3(0, 0, 0)

local round = function(x: number): number
	return math.floor(x + 0.5)
end

local function entryOf(letter: string, lp, hp, rec): string
	return string.format(
		"%s,%d,%d,%d,%d,%d,%d,%.6g,%d",
		letter,
		round(lp.x),
		round(lp.y),
		round(lp.z),
		round(hp.x),
		round(hp.y),
		round(hp.z),
		rec.top,
		if rec.canDecrease == false then 1 else 0
	)
end

local function headPlace(headGrid, F)
	local ok, p = pcall(function()
		return headGrid:ToLocal(F.grid:ToWorld(F.localPos))
	end)
	return if ok then p else F.localPos
end

-- The OwnSpeeds text for train T, whose head controller is on headGrid: an entry for each
-- of its followers and powered mounts the mod is slowing. Also returns the text without
-- the places seen from the controller, which change as the train moves, so a caller can
-- write the field only when that changes. extra is a list of entries to keep as they are.
function Speed.ownText(T, headGrid, extra: { string }?): (string, string)
	local out, key = {}, {}
	for _, F in T.followers do
		local letter = KIND_LETTER[F.kind]
		local rec = letter and tops[F.c]
		if rec and rec.lowered then
			local e = entryOf(letter, F.localPos, headPlace(headGrid, F), rec)
			table.insert(out, e)
			table.insert(key, entryOf(letter, F.localPos, ZERO, rec))
		end
	end
	for c in T.powered or {} do
		local rec = tops[c]
		if rec and rec.lowered and poweredBy[c] == T and c.alive then
			local brick = c.brick
			local ok, wp = pcall(function()
				local p = brick.position
				return brick.grid:ToWorld(Vector3(p.x, p.y, p.z))
			end)
			if ok then
				local e = entryOf("p", wp, ZERO, rec)
				table.insert(out, e)
				table.insert(key, e)
			end
		end
	end
	for _, e in extra or {} do
		table.insert(out, e)
		table.insert(key, e)
	end
	return table.concat(out, ";"), table.concat(key, ";")
end

-- The entries of an OwnSpeeds text, as { text, letter, lx, ly, lz, hx, hy, hz, top,
-- keepsBrakingOff }; entries that don't parse are left out.
function Speed.parseOwn(text: string): { any }
	local list = {}
	for e in string.gmatch(text, "[^;]+") do
		local parts = string.split(e, ",")
		local letter = parts[1]
		local v = {}
		local whole = #parts == 9
		for i = 2, 9 do
			v[i - 1] = tonumber(parts[i])
			whole = whole and v[i - 1] ~= nil
		end
		if LETTERS[letter] and whole then
			table.insert(list, {
				text = e,
				letter = letter,
				lx = v[1],
				ly = v[2],
				lz = v[3],
				hx = v[4],
				hy = v[5],
				hz = v[6],
				top = v[7],
				brakingOff = v[8] == 1,
			})
		end
	end
	return list
end

-- follower and powered mount components whose saved speed has been looked for. Kept
-- across reloads, as the speeds are.
local restored = Helpers.keep("train_signals:restored", function()
	return setmetatable({}, { __mode = "k" })
end)

-- Whether some follower of train T hasn't had its saved speed looked for yet.
function Speed.needsRestore(T): boolean
	for _, F in T.followers do
		if KIND_LETTER[F.kind] and not restored[F.c] then
			return true
		end
	end
	return false
end

-- Puts back the own speed entry e keeps for follower component c, whose field name holds
-- the lowered speed now: the train's next poll gives it its speed from there.
local function restoreOne(c, name: string, e)
	local cur = field(c, name)
	if type(cur) ~= "number" then
		return
	end
	local rec = tops[c]
	if not rec then
		rec = {}
		tops[c] = rec
	end
	rec.top = e.top
	rec.written = cur
	rec.canDecrease = if e.brakingOff then false else field(c, "canDecreaseSpeed")
	-- a motor the mod let brake keeps Can Decrease Speed on until the limit lifts
	rec.braking = e.brakingOff or nil
	rec.lowered = true
	rec.kept = e.top
	ownVersion += 1
end

-- Puts back the own speeds entries (from Speed.parseOwn) keep for train T's followers that
-- haven't been looked at yet, and for the powered mounts of network n; its head controller
-- is on headGrid. A follower takes the entry of its kind with its place on its own grid
-- that sat nearest it, seen from the controller. Returns the entries no follower or mount
-- took.
function Speed.restoreOwn(T, entries: { any }, headGrid, n): { any }
	local free = table.clone(entries)
	for _, F in T.followers do
		local letter = KIND_LETTER[F.kind]
		if letter and not restored[F.c] then
			restored[F.c] = true
			local lp = F.localPos
			local hp = headPlace(headGrid, F)
			local best, bestD = nil, (MATCH_UNITS * (F.scale or 1)) ^ 2
			for i, e in free do
				if
					e.letter == letter
					and e.lx == round(lp.x)
					and e.ly == round(lp.y)
					and e.lz == round(lp.z)
				then
					local d = (e.hx - hp.x) ^ 2 + (e.hy - hp.y) ^ 2 + (e.hz - hp.z) ^ 2
					if d <= bestD then
						best, bestD = i, d
					end
				end
			end
			if best then
				restoreOne(F.c, SPEED_FIELD[F.kind], table.remove(free, best))
			end
		end
	end
	if n then
		for i = #free, 1, -1 do
			local e = free[i]
			if e.letter == "p" then
				for c, M in n.mounts do
					if
						M.powered
						and not restored[c]
						and math.abs(M.x - e.lx) <= MOUNT_UNITS
						and math.abs(M.y - e.ly) <= MOUNT_UNITS
						and math.abs(M.z - e.lz) <= MOUNT_UNITS
					then
						-- no train may be on it now: it gets its own speed back at once, and
						-- a train on it slows it again from there
						restored[c] = true
						write(c, "speed", e.top)
						if e.brakingOff then
							write(c, "canDecreaseSpeed", false)
						end
						tops[c] = nil
						table.remove(free, i)
						break
					end
				end
			end
		end
	end
	return free
end

local function scaleVelocity(g, scale: number)
	g.velocity = g.velocity * scale
end

-- Scales the velocity of train T's grids.
function Speed.scaleGrids(T, scale: number)
	for _, g in T.grids do
		pcall(scaleVelocity, g, scale)
	end
end

-- The speed train T would run at unlimited, in studs per second: its followers' own
-- speed, a little over v for a train of free followers only or under an engine, and no
-- more than its Train Controller's Top Speed (scaled for micro rails).
function Speed.topOf(T, v: number, scale: number): number
	local top = 0
	local engine = false
	for _, F in T.followers do
		local name = SPEED_FIELD[F.kind]
		if name then
			local rec = tops[F.c]
			local t = if rec then rec.top else field(F.c, name)
			if type(t) == "number" then
				top = math.max(top, math.abs(t))
			end
			-- a motor at Speed 0 runs at its engine's speed, which the mod can't read
			if F.kind == "motor" and rec and rec.top == 0 then
				engine = true
			end
		end
	end
	if engine then
		top = math.max(top, v + 20)
	end
	if top == 0 then
		top = v + 5
	end
	if T.setTopSpeed then
		top = math.min(top, T.setTopSpeed * scale)
	end
	return top
end

-- The ramp -------------------------------------------------------------------------------

-- The curvature of link L's level curve at segment i, in radians per stud: the turn
-- between the segments either side over the distance between their middles.
function Speed.curvatureAt(L, i: number): number
	local last = #L.px - 1
	local a, b = math.clamp(i - 1, 1, last), math.clamp(i + 1, 1, last)
	if a == b then
		return 0
	end
	local ax, ay = L.px[a + 1] - L.px[a], L.py[a + 1] - L.py[a]
	local bx, by = L.px[b + 1] - L.px[b], L.py[b + 1] - L.py[b]
	local na, nb = math.sqrt(ax * ax + ay * ay), math.sqrt(bx * bx + by * by)
	if na == 0 or nb == 0 then
		return 0
	end
	local turn = math.abs(math.atan2(ax * by - ay * bx, ax * bx + ay * by))
	local dist = (L.cum[b] + L.cum[b + 1] - L.cum[a] - L.cum[a + 1]) / 2
	return if dist > 0 then turn / dist * 10 else 0
end

-- The mean curvature, in radians per stud, under train T's followers on network n.
function Speed.curvatureUnder(T, n): number
	local kc, count = 0, 0
	for _, F in T.followers do
		local L = F.link
		if L and F.net == n and F.seg then
			kc += Speed.curvatureAt(L, F.seg)
			count += 1
		end
	end
	return if count > 0 then kc / count else 0
end

-- Whether one of train T's followers on network n is within the given seconds of travel at
-- v studs per second of a mount, where the rails kick its speed.
local function nearMount(T, n, v: number, seconds: number): boolean
	local reach = math.max(v, 1) * 10 * seconds
	for _, F in T.followers do
		local L = F.link
		if L and F.net == n then
			local s = F.s or 0
			if s < reach or L.len - s < reach then
				return true
			end
		end
	end
	return false
end
Speed.nearMount = nearMount

-- The next ramp of train T while it may speed up: ramp plus accel times dt. A train that
-- falls behind its ramp (a curve drags it) would close the gap faster than its acceleration
-- once the drag ends, so a gap more than rampLagStuds over its usual one brings the ramp
-- back down toward the train's speed plus that gap, at no more than its braking rate. The
-- usual gap is learned on straight track away from mounts while the ramp rises freely.
-- While the rails push the train on faster than accel, the ramp waits for it.
function Speed.rampUp(T, n, v: number, ramp: number, accel: number, decel: number, dt: number, S)
	local up = ramp + accel * dt
	if not T.ramp or T.rampFresh or dt <= 0 then
		return up
	end
	local lag = ramp - v
	local usual = T.lagUsual or S.rampLagShare * accel
	local near = nearMount(T, n, v, S.rampMountSeconds)
	if not near and lag > 0 and lag < 3 * usual + 2 then
		if T.rampFree and Speed.curvatureUnder(T, n) < 1e-4 then
			usual += (lag - usual) * math.min(1, dt / S.rampLagSeconds)
			T.lagUsual = usual
		end
	end
	-- the train's own acceleration, over at least a few polls
	local now = T.rampAt
	if not T.rampVAt or now - T.rampVAt > 1.5 then
		T.rampVAt, T.rampV, T.rampDv = now, v, nil
	elseif now - T.rampVAt >= 0.5 then
		T.rampDv = (v - T.rampV) / (now - T.rampVAt)
		T.rampVAt, T.rampV = now, v
	end
	-- a slow train, or one the drag already slows, keeps ramping, so it never stalls
	local most = v + usual + S.rampLagStuds
	if ramp > most and not near and v >= S.rampFallMinSpeed and (T.rampDv or 0) >= 0 then
		return math.max(most, ramp - decel * dt)
	end
	-- the rails push a train on at some curves: while it gains speed faster than its
	-- acceleration, the ramp waits for it
	if (T.rampDv or 0) > accel * 1.1 and lag > 0 then
		return ramp
	end
	return up
end

return Speed
