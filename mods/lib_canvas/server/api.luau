--!nonstrict
-- The Lua API other mods require as "@lib_canvas/server/api". A handle from attach draws
-- at once, in a drawing state of the caller's own, named by its sender: other mods and the
-- gates drawing on the same display don't change it.

local Display = require("./display")

local Api = {}

-- The display component type, for Attached and Detached hooks.
Api.DisplayType = Content.Component.Get("lib_canvas:display")

local function contextOf(sender: string?): string
	return "mod:" .. string.sub(tostring(sender or "mod"), 1, 32)
end

-- The drawing handle for a display brick or its component, or nil and the reason.
-- There is one handle per display and sender.
function Api.attach(target, sender: string?)
	local comp = target
	if typeof(target) == "Brick" then
		comp = Api.DisplayType:Get(target)
		if not comp then
			return nil, "that brick has no Canvas Display component"
		end
	end
	local ok, isDisplay = pcall(function()
		return comp.alive and Api.DisplayType:Get(comp.brick) == comp
	end)
	if not ok or not isDisplay then
		return nil, "not a live display brick or display component"
	end
	return Display.Get(comp, contextOf(sender))
end

-- Places a display brick (options as Display.Create) and returns its handle for sender,
-- or nil when the spot is taken.
function Api.create(opts, sender: string?)
	local h = Display.Create(opts)
	return h and Display.Get(h.component, contextOf(sender))
end

------------------------------------------------------------------------------
-- Colors, as "#rrggbbaa" text (alpha 0..1, default 1)

local function hex(r, g, b, a): string
	local function ch(x)
		-- NaN (from hsv(math.huge, ...), say) is 0, not a channel string.format can't print
		return if x == x then math.clamp(math.floor(x + 0.5), 0, 255) else 0
	end
	return string.format("#%02x%02x%02x%02x", ch(r), ch(g), ch(b), ch((a or 1) * 255))
end

-- Red, green and blue 0..255.
function Api.rgb(r: number, g: number, b: number, a: number?): string
	return hex(r, g, b, a)
end

-- Hue 0..1 (wraps), saturation and value 0..1.
function Api.hsv(h: number, s: number, v: number, a: number?): string
	h = (h % 1) * 6
	local i = math.floor(h)
	local f = h - i
	local p, q, t = v * (1 - s), v * (1 - s * f), v * (1 - s * (1 - f))
	local r, g, b
	if i == 0 then
		r, g, b = v, t, p
	elseif i == 1 then
		r, g, b = q, v, p
	elseif i == 2 then
		r, g, b = p, v, t
	elseif i == 3 then
		r, g, b = p, q, v
	elseif i == 4 then
		r, g, b = t, p, v
	else
		r, g, b = v, p, q
	end
	return hex(r * 255, g * 255, b * 255, a)
end

local function unhex(c: string): (number, number, number, number)
	local s = string.match(tostring(c), "^#?(%x+)$")
	if s and (#s == 3 or #s == 4) then
		-- "#f80" is "#ff8800"
		s = string.gsub(s, "%x", "%0%0")
	end
	if not s or (#s ~= 6 and #s ~= 8) then
		error("lib_canvas: not a #rgb, #rgba, #rrggbb or #rrggbbaa color: " .. tostring(c), 3)
	end
	local r, g, b =
		tonumber(string.sub(s, 1, 2), 16),
		tonumber(string.sub(s, 3, 4), 16),
		tonumber(string.sub(s, 5, 6), 16)
	local a = if #s == 8 then tonumber(string.sub(s, 7, 8), 16) / 255 else 1
	return r, g, b, a
end

-- Blends two "#rgb", "#rgba", "#rrggbb" or "#rrggbbaa" colors; t 0..1 is clamped.
function Api.mix(a: string, b: string, t: number): string
	t = math.clamp(t, 0, 1)
	local r1, g1, b1, a1 = unhex(a)
	local r2, g2, b2, a2 = unhex(b)
	return hex(r1 + (r2 - r1) * t, g1 + (g2 - g1) * t, b1 + (b2 - b1) * t, a1 + (a2 - a1) * t)
end

------------------------------------------------------------------------------
-- Loops

-- from start: the logger
local log = print

function Api.start(helpers)
	log = helpers.logger()
end

-- Calls fn(d, time, dt, frame) fps times a second (default 20) while the display
-- exists, once it's ready. An error in fn is logged and the loop goes on. Returns a
-- handle with :stop().
function Api.loop(d, fps: number?, fn: (any, number, number, number) -> ())
	local period = 1 / math.clamp(fps or 20, 1, 60)
	local running = true
	local start = os.clock()
	local acc, count = period, 0 -- the first frame draws at once
	local last, lastCall = start, nil
	local conn
	conn = task.every(0, function()
		local now = os.clock()
		local dt = now - last
		last = now
		if not running or not d.alive then
			running = false
			task.cancel(conn)
			return
		end
		if not d.ready then
			return
		end
		acc += dt
		if acc < period then
			return
		end
		-- keep the leftover so the rate averages out to fps
		acc = math.min(acc - period, period)
		count += 1
		local step = if lastCall then now - lastCall else 0
		lastCall = now
		local ok, err = pcall(fn, d, now - start, step, count)
		if not ok then
			log("loop error: " .. tostring(err))
		end
	end)
	return {
		stop = function()
			running = false
		end,
	}
end

return Api
