--!nonstrict
-- The Canvas gates: one call per gate in define/gate_specs.luau, run by lib_helpers' gate
-- runner. All gates on a display share one drawing context, "gates", so a Set Fill Color on
-- one gate colors what a Fill Rectangle on the next draws. Lua and other mods keep their
-- own contexts.
--
-- Gate time is shared by every display: once the Canvas Limits rule's gate time (see
-- rule.luau) is spent in a tick, later gates wait for the next tick, in the order they were
-- pulsed, as drawing commands do.

local Display = require("./display")
local Specs = require("../define/gate_specs")

local Gates = {}

local Rule = require("./rule")
local CONTEXT = "gates"

-- from start: lib_helpers' coercions
local finite, xy, text

local CAPS = { [0] = "butt", "round", "square" }
local JOINS = { [0] = "miter", "round", "bevel" }
local BLENDS = { [0] = "normal", "replace", "add", "multiply" }

local function toLinear(c: number): number
	c /= 255
	return if c <= 0.04045 then c / 12.92 else ((c + 0.055) / 1.055) ^ 2.4
end

-- Each returns its outputs by field name, nothing, or false when the run failed.
local RUN = {}

function RUN.clear_canvas(cv)
	cv:clear()
end
function RUN.present_canvas(cv, c, s)
	s.presentWanted = true
end
function RUN.get_canvas_size(cv, c, s)
	return { Width = cv.w, Height = cv.h, Ready = s.L ~= nil and not s.building }
end
function RUN.get_pixel_color(cv, c)
	local x, y = xy(c.Position)
	local rgb = cv:getPixel(x, y)
	if not rgb then
		return false
	end
	return {
		Color = Color(toLinear(rgb // 65536), toLinear((rgb // 256) % 256), toLinear(rgb % 256), 1),
	}
end
function RUN.canvas_world_to_screen(cv, c, s)
	local o, d = c.Origin, c.Direction
	if typeof(o) ~= "Vector3" or typeof(d) ~= "Vector3" then
		return { X = 0, Y = 0, Hit = false }
	end
	local x, y, hit = Display.worldToScreen(s, o, d)
	return { X = x, Y = y, Hit = hit }
end
function RUN.save_drawing_state(cv)
	cv:save()
end
function RUN.restore_drawing_state(cv)
	cv:restore()
end
function RUN.reset_drawing_state(cv)
	cv:resetState()
end
function RUN.set_clip_rectangle(cv, c)
	local x, y = xy(c.Position)
	local w, h = xy(c.Size)
	cv:clipRect(x, y, w, h)
end
function RUN.reset_clip(cv)
	cv:resetClip()
end

function RUN.set_fill_color(cv, c)
	cv:set("fillStyle", c.Color)
end
function RUN.set_outline_color(cv, c)
	cv:set("strokeStyle", c.Color)
end
function RUN.set_line_width(cv, c)
	cv:set("lineWidth", finite(c.Width))
end
function RUN.set_line_ends(cv, c)
	cv:set("lineCap", CAPS[finite(c.Cap)] or "butt")
	cv:set("lineJoin", JOINS[finite(c.Join)] or "miter")
	cv:set("miterLimit", math.max(1, finite(c.MiterLimit)))
end
function RUN.set_opacity(cv, c)
	cv:set("globalAlpha", finite(c.Opacity))
end
function RUN.set_blend_mode(cv, c)
	cv:set("globalCompositeOperation", BLENDS[finite(c.Mode)] or "normal")
end
function RUN.set_shadow(cv, c)
	local x, y = xy(c.ShadowOffset)
	cv:set("shadowColor", c.ShadowColor)
	cv:set("shadowOffsetX", x)
	cv:set("shadowOffsetY", y)
	cv:set("shadowBlur", finite(c.Blur))
end

local function boxCall(method: string)
	return function(cv, c)
		local x, y = xy(c.Position)
		local w, h = xy(c.Size)
		if w > 0 and h > 0 then
			cv[method](cv, x, y, w, h)
		end
	end
end
RUN.fill_rectangle = boxCall("fillRect")
RUN.outline_rectangle = boxCall("strokeRect")
RUN.clear_rectangle = boxCall("clearRect")

local function circleCall(method: string)
	return function(cv, c)
		local x, y = xy(c.Center)
		local r = finite(c.Radius)
		if r > 0 then
			cv[method](cv, x, y, r)
		end
	end
end
RUN.fill_circle = circleCall("fillCircle")
RUN.outline_circle = circleCall("strokeCircle")

local function ellipseCall(method: string)
	return function(cv, c)
		local x, y = xy(c.Center)
		local rx, ry = xy(c.Radius)
		if rx > 0 and ry > 0 then
			cv[method](cv, x, y, rx, ry)
		end
	end
end
RUN.fill_ellipse = ellipseCall("fillEllipse")
RUN.outline_ellipse = ellipseCall("strokeEllipse")

local function roundCall(method: string)
	return function(cv, c)
		local x, y = xy(c.Position)
		local w, h = xy(c.Size)
		if w > 0 and h > 0 then
			cv[method](cv, x, y, w, h, math.max(0, finite(c.CornerRadius)))
		end
	end
end
RUN.fill_rounded_rectangle = roundCall("fillRoundRect")
RUN.outline_rounded_rectangle = roundCall("strokeRoundRect")

function RUN.fill_triangle(cv, c)
	local ax, ay = xy(c.PointA)
	local bx, by = xy(c.PointB)
	local px, py = xy(c.PointC)
	cv:fillTriangle(ax, ay, bx, by, px, py)
end
function RUN.draw_line(cv, c)
	local x1, y1 = xy(c.Start)
	local x2, y2 = xy(c.End)
	cv:line(x1, y1, x2, y2)
end
function RUN.set_pixel(cv, c)
	local x, y = xy(c.Position)
	cv:point(x, y)
end

-- Transforms. Gate angles are degrees, clockwise on the canvas (y points down).
local RAD = math.pi / 180

function RUN.move_origin(cv, c)
	local x, y = xy(c.Offset)
	cv:translate(x, y)
end
function RUN.rotate_drawing(cv, c)
	cv:rotate(finite(c.Angle) * RAD)
end
function RUN.scale_drawing(cv, c)
	local x, y = xy(c.Scale)
	cv:scale(x, y)
end
function RUN.set_transform(cv, c)
	cv:setTransform(finite(c.A), finite(c.B), finite(c.C), finite(c.D), finite(c.E), finite(c.F))
end
function RUN.reset_transform(cv)
	cv:resetTransform()
end

-- Paths
function RUN.start_path(cv, c)
	local x, y = xy(c.Position)
	cv:beginPath()
	cv:moveTo(x, y)
end
function RUN.line_to(cv, c)
	local x, y = xy(c.Position)
	cv:lineTo(x, y)
end
function RUN.curve_to(cv, c)
	local cx, cy = xy(c.Control)
	local x, y = xy(c.Position)
	cv:quadraticCurveTo(cx, cy, x, y)
end
function RUN.bezier_curve_to(cv, c)
	local ax, ay = xy(c.ControlA)
	local bx, by = xy(c.ControlB)
	local x, y = xy(c.Position)
	cv:bezierCurveTo(ax, ay, bx, by, x, y)
end
function RUN.add_arc(cv, c)
	local x, y = xy(c.Center)
	local r = finite(c.Radius)
	if r < 0 then
		return false
	end
	cv:arc(
		x,
		y,
		r,
		finite(c.StartAngle) * RAD,
		finite(c.EndAngle) * RAD,
		c.Counterclockwise == true
	)
end
function RUN.arc_to(cv, c)
	local cx, cy = xy(c.Corner)
	local x, y = xy(c.Position)
	cv:arcTo(cx, cy, x, y, math.max(0, finite(c.Radius)))
end
function RUN.add_rectangle(cv, c)
	local x, y = xy(c.Position)
	local w, h = xy(c.Size)
	local r = math.max(0, finite(c.CornerRadius))
	if r > 0 then
		cv:roundRect(x, y, w, h, r)
	else
		cv:rect(x, y, w, h)
	end
end
function RUN.close_path(cv)
	cv:closePath()
end
function RUN.fill_path(cv, c)
	cv:fill(if c.EvenOdd == true then "evenodd" else "nonzero")
end
function RUN.outline_path(cv)
	cv:stroke()
end

-- Text
local FONTS = { [0] = "Tiny", "Normal" }
local ALIGN = { Left = "left", Center = "center", Right = "right" }

function RUN.set_font(cv, c)
	local spec = FONTS[finite(c.Font)] or "Normal"
	local px = math.floor(finite(c.FontSize))
	if px > 0 then
		spec = px .. "px " .. spec
	end
	cv:set("font", spec)
end
function RUN.draw_text(cv, c)
	local j = c.Justification
	cv:set("textAlign", ALIGN[j and j.name] or "left")
	local x, y = xy(c.Position)
	return { Width = cv:fillText(text(c.Text), x, y) }
end
function RUN.measure_text(cv, c)
	local m = cv:measureText(text(c.Text))
	return { Width = m.width, Height = m.height }
end

-- Outputs a gate sets when it fails before its call runs; the rest keep their values.
local NO_DISPLAY = {
	canvas_world_to_screen = { Hit = false },
}

-- The runner's call for one gate: finds the display wired into Canvas and runs the call
-- in the gates' drawing context.
local function call(id: string)
	local fn = RUN[id]
	local function noDisplay(c, why: string)
		for k, v in NO_DISPLAY[id] or {} do
			pcall(function()
				c[k] = v
			end)
		end
		return false, why
	end
	return function(c)
		local s = Display.stateOf(c.Canvas)
		if not s then
			return noDisplay(c, "Canvas isn't wired to a Canvas Display")
		end
		if s.blocked then
			return noDisplay(c, "the display is blocked")
		end
		local cv = Display.ensureCanvas(s)
		Display.useContext(s, CONTEXT)
		local ok, result = pcall(fn, cv, c, s)
		if not ok then
			Display.noteError(s, "gates: " .. id .. ": " .. tostring(result))
			error(result, 0)
		end
		return result
	end
end

function Gates.start(helpers)
	finite, xy, text = helpers.finite, helpers.xy, helpers.text
	local calls = {}
	for _, g in Specs do
		assert(RUN[g.id], "no call for gate " .. g.id)
		calls[g.id] = call(g.id)
	end
	-- a failed run leaves the outputs as they were: the gates have no Error output
	helpers
		.gates({
			mod = "lib_canvas",
			specs = Specs,
			run = calls,
			exec = true,
			keepOutputs = true,
			-- seconds of gate calls per tick, all displays
			tickSeconds = function()
				return Rule().gateSeconds
			end,
			name = "Canvas",
		})
		:start()
end

return Gates
