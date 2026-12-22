--!nonstrict
-- The drawing state (styles, save and restore), transform, clip, clear, and the shape
-- calls: rectangles, circles, ellipses, round rectangles, points, lines, and triangles.

local Font = require("./font")

local floor, min, max, abs, cos, sin, pi =
	math.floor, math.min, math.max, math.abs, math.cos, math.sin, math.pi
local readu32, writeu32 = buffer.readu32, buffer.writeu32

local M = {}

function M.make(P)
	local Canvas = P.Canvas
	local F = P.fill
	local parseColor, hex, defaultState, copyState =
		F.parseColor, F.hex, F.defaultState, F.copyState
	local span, resetSpans, cover, polySpans = F.span, F.resetSpans, F.cover, F.polySpans
	local rectSpans, ellipseSpans, ellipseRingSpans =
		F.rectSpans, F.ellipseSpans, F.ellipseRingSpans
	local fitRadii, roundRectSpans = F.fitRadii, F.roundRectSpans

	------------------------------------------------------------------------------
	-- State

	local BLENDS = {
		["normal"] = "normal",
		["source-over"] = "normal",
		["replace"] = "replace",
		["copy"] = "replace",
		["add"] = "add",
		["lighter"] = "add",
		["multiply"] = "multiply",
	}

	local PROPS = {}

	function PROPS.fillStyle(st, v)
		local rgb, a = parseColor(v)
		st.fill, st.fillA = rgb, if rgb then a else 0
	end
	function PROPS.strokeStyle(st, v)
		local rgb, a = parseColor(v)
		st.stroke, st.strokeA = rgb, if rgb then a else 0
	end
	function PROPS.shadowColor(st, v)
		local rgb, a = parseColor(v)
		st.shadow, st.shadowA = rgb or 0, if rgb then a else 0
	end
	function PROPS.lineWidth(st, v)
		if type(v) == "number" and v > 0 and v == v then
			st.lineWidth = min(v, 1024)
		end
	end
	function PROPS.lineCap(st, v)
		if v == "butt" or v == "round" or v == "square" then
			st.lineCap = v
		end
	end
	function PROPS.lineJoin(st, v)
		if v == "miter" or v == "round" or v == "bevel" then
			st.lineJoin = v
		end
	end
	function PROPS.miterLimit(st, v)
		if type(v) == "number" and v > 0 then
			st.miterLimit = v
		end
	end
	function PROPS.globalAlpha(st, v)
		if type(v) == "number" and v == v then
			st.alpha = math.clamp(v, 0, 1)
		end
	end
	function PROPS.globalCompositeOperation(st, v)
		if BLENDS[v] then
			st.blend = BLENDS[v]
		end
	end
	PROPS.blendMode = PROPS.globalCompositeOperation
	function PROPS.font(st, v)
		if type(v) ~= "string" then
			return
		end
		local f, s = Font.parse(v)
		if f then
			st.font, st.fontScale, st.fontSpec = f, s, v
		end
	end
	function PROPS.textAlign(st, v)
		if v == "start" then
			v = "left"
		elseif v == "end" then
			v = "right"
		end
		if v == "left" or v == "center" or v == "right" then
			st.textAlign = v
		end
	end
	function PROPS.textBaseline(st, v)
		if v == "hanging" then
			v = "top"
		elseif v == "alphabetic" or v == "ideographic" then
			v = "bottom"
		end
		if v == "top" or v == "middle" or v == "bottom" then
			st.textBaseline = v
		end
	end
	function PROPS.shadowOffsetX(st, v)
		if type(v) == "number" and v == v then
			st.shadowX = math.clamp(v, -256, 256)
		end
	end
	function PROPS.shadowOffsetY(st, v)
		if type(v) == "number" and v == v then
			st.shadowY = math.clamp(v, -256, 256)
		end
	end
	function PROPS.shadowBlur(st, v)
		if type(v) == "number" and v == v then
			st.shadowBlur = math.clamp(v, 0, 8)
		end
	end

	local GETTERS = {
		fillStyle = function(st)
			return if st.fill then hex(st.fill, st.fillA) else "none"
		end,
		strokeStyle = function(st)
			return if st.stroke then hex(st.stroke, st.strokeA) else "none"
		end,
		shadowColor = function(st)
			return hex(st.shadow, st.shadowA)
		end,
		lineWidth = function(st)
			return st.lineWidth
		end,
		lineCap = function(st)
			return st.lineCap
		end,
		lineJoin = function(st)
			return st.lineJoin
		end,
		miterLimit = function(st)
			return st.miterLimit
		end,
		globalAlpha = function(st)
			return st.alpha
		end,
		globalCompositeOperation = function(st)
			return st.blend
		end,
		font = function(st)
			return st.fontSpec
		end,
		textAlign = function(st)
			return st.textAlign
		end,
		textBaseline = function(st)
			return st.textBaseline
		end,
		shadowOffsetX = function(st)
			return st.shadowX
		end,
		shadowOffsetY = function(st)
			return st.shadowY
		end,
		shadowBlur = function(st)
			return st.shadowBlur
		end,
	}

	function Canvas:set(name: string, value: any): boolean
		local p = PROPS[name]
		if not p then
			return false
		end
		p(self.state, value)
		return true
	end

	function Canvas:get(name: string): any
		local g = GETTERS[name]
		return if g then g(self.state) else nil
	end

	function Canvas:save()
		if #self.stack >= 64 then
			self:fail("save: at most 64 states can be saved")
			return
		end
		table.insert(self.stack, copyState(self.state))
	end

	function Canvas:restore()
		local s = table.remove(self.stack)
		if s then
			self.state = s
		end
	end

	-- Canvas 2D reset(): default state, empty path and stack, pixels cleared.
	function Canvas:reset()
		self:resetState()
		self:clear()
	end

	-- Default state, empty path and save stack; the pixels stay.
	function Canvas:resetState()
		self.state = defaultState()
		self.stack = {}
		self.path = {}
		self.pathFull = nil
		self.pathPoints = 0
	end

	-- The drawing state (styles, transform, clip, save stack and path), so
	-- several writers can share one canvas without seeing each other's state.
	function Canvas:context()
		return {
			state = self.state,
			stack = self.stack,
			path = self.path,
			pathFull = self.pathFull,
			pathPoints = self.pathPoints,
		}
	end

	function Canvas:setContext(ctx)
		if ctx then
			self.state, self.stack, self.path = ctx.state, ctx.stack, ctx.path
			self.pathFull, self.pathPoints = ctx.pathFull, ctx.pathPoints or 0
		else
			self:resetState()
		end
	end

	------------------------------------------------------------------------------
	-- Transform

	function Canvas:transform(a, b, c, d, e, f)
		local s = self.state
		s.a, s.b, s.c, s.d, s.e, s.f =
			s.a * a + s.c * b,
			s.b * a + s.d * b,
			s.a * c + s.c * d,
			s.b * c + s.d * d,
			s.a * e + s.c * f + s.e,
			s.b * e + s.d * f + s.f
	end

	function Canvas:setTransform(a, b, c, d, e, f)
		local s = self.state
		s.a, s.b, s.c, s.d, s.e, s.f = a, b, c, d, e, f
	end

	function Canvas:resetTransform()
		self:setTransform(1, 0, 0, 1, 0, 0)
	end

	function Canvas:translate(x, y)
		self:transform(1, 0, 0, 1, x, y)
	end

	function Canvas:scale(x, y)
		self:transform(x, 0, 0, y or x, 0, 0)
	end

	function Canvas:rotate(angle)
		local c, s = cos(angle), sin(angle)
		-- snap near-exact quarter turns so axis-aligned fast paths still apply
		if abs(c) < 1e-12 then
			c = 0
		end
		if abs(s) < 1e-12 then
			s = 0
		end
		self:transform(c, s, -s, c, 0, 0)
	end

	------------------------------------------------------------------------------
	-- Clip (rectangles only, intersected)

	function Canvas:clipRect(x, y, w, h)
		local ax, ay = self:tx(x, y)
		local bx, by = self:tx(x + w, y + h)
		local cx, cy = self:tx(x + w, y)
		local dx, dy = self:tx(x, y + h)
		local x0, x1 = min(ax, bx, cx, dx), max(ax, bx, cx, dx)
		local y0, y1 = min(ay, by, cy, dy), max(ay, by, cy, dy)
		local s0, e0 = cover(x0, x1)
		local s1, e1 = cover(y0, y1)
		local st = self.state
		st.clipX0, st.clipX1 = max(st.clipX0, s0), min(st.clipX1, e0)
		st.clipY0, st.clipY1 = max(st.clipY0, s1), min(st.clipY1, e1)
	end

	function Canvas:resetClip()
		local st = self.state
		st.clipX0, st.clipY0, st.clipX1, st.clipY1 = -math.huge, -math.huge, math.huge, math.huge
	end

	------------------------------------------------------------------------------
	-- Frame

	-- Fill the whole screen (SDL_RenderClear); ignores clip, alpha and blend.
	function Canvas:clear(color: any?)
		local rgb = self.background
		if color ~= nil then
			rgb = parseColor(color) or self.background
		end
		local fb = self.fb
		for i = 0, self.w * self.h - 1 do
			writeu32(fb, i * 4, rgb)
		end
		self:markDirty(0, 0, self.w, self.h)
	end

	function Canvas:setBackground(color: any)
		local rgb = parseColor(color)
		if not rgb or rgb == self.background then
			return
		end
		local old = self.background
		self.background = rgb
		local fb = self.fb
		for i = 0, self.w * self.h - 1 do
			if readu32(fb, i * 4) == old then
				writeu32(fb, i * 4, rgb)
			end
		end
		self:markDirty(0, 0, self.w, self.h)
	end

	------------------------------------------------------------------------------
	-- Rectangles

	-- Runs draw with an empty path of its own, then puts the path being built
	-- back: shape calls drawn as paths leave it alone, as strokeRect does in
	-- Canvas 2D.
	local function withOwnPath(self, draw: () -> ())
		local path, full, points = self.path, self.pathFull, self.pathPoints
		self.path, self.pathFull, self.pathPoints = {}, nil, 0
		local ok, err = pcall(draw)
		self.path, self.pathFull, self.pathPoints = path, full, points
		if not ok then
			error(err, 0)
		end
	end

	function Canvas:rectSpansUser(x, y, w, h): boolean
		if self:axisAligned() then
			local x0, y0 = self:tx(x, y)
			local x1, y1 = self:tx(x + w, y + h)
			rectSpans(x0, y0, x1, y1)
			return true
		end
		local ax, ay = self:tx(x, y)
		local bx, by = self:tx(x + w, y)
		local cx, cy = self:tx(x + w, y + h)
		local dx, dy = self:tx(x, y + h)
		return polySpans({ { ax, ay, bx, by, cx, cy, dx, dy } }, "nonzero", 0, self.h)
	end

	function Canvas:fillRect(x, y, w, h)
		local st = self.state
		self:rectSpansUser(x, y, w, h)
		self:paint(st.fill, st.fillA)
	end

	-- Outline drawn inside the rect's pixels, lineWidth thick (SDL_RenderRect).
	function Canvas:strokeRect(x, y, w, h)
		local st = self.state
		if w < 0 then
			x, w = x + w, -w
		end
		if h < 0 then
			y, h = y + h, -h
		end
		local lw = st.lineWidth
		if self:axisAligned() then
			local x0, y0 = self:tx(x, y)
			local x1, y1 = self:tx(x + w, y + h)
			if x1 < x0 then
				x0, x1 = x1, x0
			end
			if y1 < y0 then
				y0, y1 = y1, y0
			end
			local t = lw * self:scaleFactor()
			roundRectSpans(x0, y0, x1, y1, 0, 0, 0, 0, t)
		else
			withOwnPath(self, function()
				self:rect(x + lw / 2, y + lw / 2, w - lw, h - lw)
				self:strokePath(st.stroke, st.strokeA)
			end)
			return
		end
		self:paint(st.stroke, st.strokeA)
	end

	-- Clear to the background color, ignoring alpha, blend and shadow.
	function Canvas:clearRect(x, y, w, h)
		self:rectSpansUser(x, y, w, h)
		self:blit(self.background, 1, "replace")
		resetSpans()
	end

	------------------------------------------------------------------------------
	-- Circles, ellipses and round rects (exact curves when axis-aligned)

	function Canvas:ellipseShape(x, y, rx, ry, stroke: boolean)
		local st = self.state
		if self:axisAligned() then
			local cx, cy = self:tx(x, y)
			local sx, sy = abs(st.a) * rx, abs(st.d) * ry
			if stroke then
				ellipseRingSpans(cx, cy, sx, sy, st.lineWidth * self:scaleFactor())
			else
				ellipseSpans(cx, cy, sx, sy)
			end
			return true
		end
		withOwnPath(self, function()
			if stroke then
				local lw = st.lineWidth
				self:ellipse(x, y, max(0, rx - lw / 2), max(0, ry - lw / 2), 0, 0, 2 * pi)
				self:closePath()
				self:strokePath(st.stroke, st.strokeA)
			else
				self:ellipse(x, y, rx, ry, 0, 0, 2 * pi)
				self:fillPath(st.fill, st.fillA, "nonzero")
			end
		end)
		return false
	end

	function Canvas:fillCircle(x, y, r)
		if self:ellipseShape(x, y, r, r, false) then
			self:paint(self.state.fill, self.state.fillA)
		end
	end

	function Canvas:strokeCircle(x, y, r)
		if self:ellipseShape(x, y, r, r, true) then
			self:paint(self.state.stroke, self.state.strokeA)
		end
	end

	function Canvas:fillEllipse(x, y, rx, ry)
		if self:ellipseShape(x, y, rx, ry, false) then
			self:paint(self.state.fill, self.state.fillA)
		end
	end

	function Canvas:strokeEllipse(x, y, rx, ry)
		if self:ellipseShape(x, y, rx, ry, true) then
			self:paint(self.state.stroke, self.state.strokeA)
		end
	end

	local function radii(r, r2, r3, r4)
		if type(r) == "table" then
			local n = #r
			if n == 1 then
				return r[1], r[1], r[1], r[1]
			end
			if n == 2 then
				return r[1], r[2], r[1], r[2]
			end
			if n == 3 then
				return r[1], r[2], r[3], r[2]
			end
			return r[1] or 0, r[2] or 0, r[3] or 0, r[4] or 0
		end
		r = r or 0
		if r2 == nil then
			return r, r, r, r
		end
		return r, r2, r3 or r, r4 or r2
	end

	function Canvas:roundRectShape(x, y, w, h, stroke: boolean, r, r2, r3, r4)
		local st = self.state
		if w < 0 then
			x, w = x + w, -w
		end
		if h < 0 then
			y, h = y + h, -h
		end
		local tl, tr, br, bl = fitRadii(w, h, radii(r, r2, r3, r4))
		if self:axisAligned() then
			local x0, y0 = self:tx(x, y)
			local x1, y1 = self:tx(x + w, y + h)
			if x1 < x0 then
				x0, x1 = x1, x0
			end
			if y1 < y0 then
				y0, y1 = y1, y0
			end
			local k = self:scaleFactor()
			roundRectSpans(
				x0,
				y0,
				x1,
				y1,
				tl * k,
				tr * k,
				br * k,
				bl * k,
				if stroke then st.lineWidth * k else nil
			)
			return true
		end
		withOwnPath(self, function()
			if stroke then
				local lw = st.lineWidth
				self:roundRect(x + lw / 2, y + lw / 2, w - lw, h - lw, {
					max(0, tl - lw / 2),
					max(0, tr - lw / 2),
					max(0, br - lw / 2),
					max(0, bl - lw / 2),
				})
				self:strokePath(st.stroke, st.strokeA)
			else
				self:roundRect(x, y, w, h, { tl, tr, br, bl })
				self:fillPath(st.fill, st.fillA, "nonzero")
			end
		end)
		return false
	end

	function Canvas:fillRoundRect(x, y, w, h, r, r2, r3, r4)
		if self:roundRectShape(x, y, w, h, false, r, r2, r3, r4) then
			self:paint(self.state.fill, self.state.fillA)
		end
	end

	function Canvas:strokeRoundRect(x, y, w, h, r, r2, r3, r4)
		if self:roundRectShape(x, y, w, h, true, r, r2, r3, r4) then
			self:paint(self.state.stroke, self.state.strokeA)
		end
	end

	------------------------------------------------------------------------------
	-- Points, lines, triangles (SDL-style helpers)

	function Canvas:point(x, y)
		local dx, dy = self:tx(x, y)
		span(floor(dy), floor(dx), floor(dx) + 1)
		self:paint(self.state.fill, self.state.fillA)
	end

	-- line and fillTriangle draw through a path of their own, so the path being
	-- built stays.
	function Canvas:line(x1, y1, x2, y2)
		withOwnPath(self, function()
			self:moveTo(x1, y1)
			self:lineTo(x2, y2)
			self:stroke()
		end)
	end

	function Canvas:fillTriangle(x1, y1, x2, y2, x3, y3, radius)
		withOwnPath(self, function()
			if radius and radius > 0 then
				local mx, my = (x1 + x2) / 2, (y1 + y2) / 2
				self:moveTo(mx, my)
				self:arcTo(x2, y2, x3, y3, radius)
				self:arcTo(x3, y3, x1, y1, radius)
				self:arcTo(x1, y1, x2, y2, radius)
			else
				self:moveTo(x1, y1)
				self:lineTo(x2, y2)
				self:lineTo(x3, y3)
			end
			self:closePath()
			self:fill()
		end)
	end
	Canvas.triangle = Canvas.fillTriangle

	return {
		PROPS = PROPS,
		GETTERS = GETTERS,
		radii = radii,
	}
end

return M
