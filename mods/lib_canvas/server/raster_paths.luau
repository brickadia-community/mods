--!nonstrict
-- Paths (moveTo, lineTo, arcs, curves and the rest), fill, and strokes.

local ceil, min, max, abs, sqrt, cos, sin, pi =
	math.ceil, math.min, math.max, math.abs, math.sqrt, math.cos, math.sin, math.pi

local M = {}

function M.make(P)
	local Canvas = P.Canvas
	local F = P.fill
	local cover, polySpans, lineSpans, fitRadii = F.cover, F.polySpans, F.lineSpans, F.fitRadii
	local SY, SX0, SX1 = F.SY, F.SX0, F.SX1
	local resetSpans, spanCount, setSpanCount = F.resetSpans, F.spanCount, F.setSpanCount
	local setWindow = F.setWindow
	local MAX_EDGES, MAX_ROW_EDGES = F.MAX_EDGES, F.MAX_ROW_EDGES
	local radii = P.shapes.radii

	local TOLERANCE = 0.25 -- max flattening error in pixels
	-- Edge rows one fill or outline may scan by default: each edge counts once for every
	-- pixel row it crosses. A full-height bar of a chart is 2 x 256; past this, a path is
	-- hundreds of thin stripes and costs several milliseconds.
	local MAX_EDGE_ROWS = 32768

	------------------------------------------------------------------------------
	-- Flattening (user space -> device points appended to out)

	local function arcSegments(r: number, sweep: number): number
		if r <= TOLERANCE then
			return 4
		end
		local step = 2 * math.acos(max(-1, 1 - TOLERANCE / r))
		return math.clamp(ceil(abs(sweep) / step), 4, 512)
	end

	------------------------------------------------------------------------------
	-- Paths (stored in device coordinates)

	function Canvas:beginPath()
		self.pathFull = nil
		self.path = {}
		self.pathPoints = 0
	end

	local function current(self)
		local p = self.path
		return p[#p]
	end

	local MAX_SUBPATHS = 4096
	local MAX_PATH_POINTS = 16384 -- points in all of a path's shapes

	-- Whether the path can take k more points. Past the limit the path is full: later
	-- points would join the wrong shape, so they are dropped too until the next beginPath.
	local function roomFor(self, k: number): boolean
		if self.pathFull then
			return false
		end
		if (self.pathPoints or 0) + k > MAX_PATH_POINTS then
			self.pathFull = true
			self:fail(
				"a path holds at most "
					.. MAX_PATH_POINTS
					.. " points; later points were dropped until the next beginPath"
			)
			return false
		end
		self.pathPoints = (self.pathPoints or 0) + k
		return true
	end

	function Canvas:moveTo(x, y)
		local dx, dy = self:tx(x, y)
		if #self.path >= MAX_SUBPATHS then
			-- later points would join the last shape: drop them too until the
			-- next beginPath
			self:fail(
				"a path holds at most "
					.. MAX_SUBPATHS
					.. " shapes; later points were dropped until the next beginPath"
			)
			self.pathFull = true
			return
		end
		if roomFor(self, 1) then
			table.insert(self.path, { pts = { dx, dy }, closed = false })
		end
	end

	local function addDevice(self, dx, dy)
		if self.pathFull then
			return
		end
		local sp = current(self)
		if not sp then
			if roomFor(self, 1) then
				table.insert(self.path, { pts = { dx, dy }, closed = false })
			end
			return
		end
		if sp.closed then
			if #self.path >= MAX_SUBPATHS then
				self:fail(
					"a path holds at most "
						.. MAX_SUBPATHS
						.. " shapes; later points were dropped until the next beginPath"
				)
				return
			end
			if not roomFor(self, 1) then
				return
			end
			local nsp = { pts = { sp.pts[1], sp.pts[2] }, closed = false }
			table.insert(self.path, nsp)
			sp = nsp
		end
		local pts = sp.pts
		local n = #pts
		if n >= 2 and pts[n - 1] == dx and pts[n] == dy then
			return
		end
		if n >= 16384 then
			self:fail("a shape holds at most 8192 points; later points were dropped")
			return
		end
		if roomFor(self, 1) then
			pts[n + 1], pts[n + 2] = dx, dy
		end
	end

	function Canvas:lineTo(x, y)
		local dx, dy = self:tx(x, y)
		addDevice(self, dx, dy)
	end

	function Canvas:closePath()
		local sp = current(self)
		if sp and #sp.pts >= 2 then
			sp.closed = true
		end
	end

	function Canvas:rect(x, y, w, h)
		self:moveTo(x, y)
		self:lineTo(x + w, y)
		self:lineTo(x + w, y + h)
		self:lineTo(x, y + h)
		self:closePath()
	end

	-- Current point in user space (inverse transform of the last device point).
	local function lastUser(self): (number?, number?)
		local sp = current(self)
		if not sp then
			return nil, nil
		end
		local pts = sp.pts
		local dx, dy = pts[#pts - 1], pts[#pts]
		if sp.closed then
			-- after a closed shape, drawing goes on from its start
			dx, dy = pts[1], pts[2]
		end
		local s = self.state
		local det = s.a * s.d - s.b * s.c
		if det == 0 then
			return nil, nil
		end
		local x, y = dx - s.e, dy - s.f
		return (s.d * x - s.c * y) / det, (-s.b * x + s.a * y) / det
	end

	function Canvas:ellipse(x, y, rx, ry, rotation, a0, a1, ccw)
		rotation = rotation or 0
		if rx < 0 or ry < 0 then
			self:fail("arc and ellipse: a radius can't be negative")
			return
		end
		local sweep = a1 - a0
		if ccw then
			if sweep > 0 then
				sweep = sweep % (2 * pi) - 2 * pi
				if sweep == -2 * pi and a1 - a0 >= 2 * pi then
					sweep = -2 * pi
				end
			end
			if a0 - a1 >= 2 * pi then
				sweep = -2 * pi
			end
		else
			if sweep < 0 then
				sweep = sweep % (2 * pi)
			end
			if a1 - a0 >= 2 * pi then
				sweep = 2 * pi
			end
		end
		local n = arcSegments(max(rx, ry) * self:scaleFactor(), sweep)
		local cr, sr = cos(rotation), sin(rotation)
		for i = 0, n do
			local t = a0 + sweep * i / n
			local px, py = rx * cos(t), ry * sin(t)
			local ux, uy = x + px * cr - py * sr, y + px * sr + py * cr
			self:lineTo(ux, uy)
		end
	end

	function Canvas:arc(x, y, r, a0, a1, ccw)
		self:ellipse(x, y, r, r, 0, a0, a1, ccw)
	end

	function Canvas:arcTo(x1, y1, x2, y2, r)
		local x0, y0 = lastUser(self)
		if x0 == nil then
			self:moveTo(x1, y1)
			return
		end
		if r <= 0 then
			self:lineTo(x1, y1)
			return
		end
		local ax, ay = x0 - x1, y0 - y1
		local bx, by = x2 - x1, y2 - y1
		local la, lb = sqrt(ax * ax + ay * ay), sqrt(bx * bx + by * by)
		if la < 1e-9 or lb < 1e-9 then
			self:lineTo(x1, y1)
			return
		end
		ax, ay, bx, by = ax / la, ay / la, bx / lb, by / lb
		local cosT = ax * bx + ay * by
		if abs(cosT) > 1 - 1e-9 then
			self:lineTo(x1, y1)
			return
		end
		local theta = math.acos(cosT)
		local dist = r / math.tan(theta / 2)
		local t1x, t1y = x1 + ax * dist, y1 + ay * dist
		local t2x, t2y = x1 + bx * dist, y1 + by * dist
		local bisx, bisy = ax + bx, ay + by
		local bl = sqrt(bisx * bisx + bisy * bisy)
		local cd = r / sin(theta / 2)
		local cx, cy = x1 + bisx / bl * cd, y1 + bisy / bl * cd
		local s0 = math.atan2(t1y - cy, t1x - cx)
		local s1 = math.atan2(t2y - cy, t2x - cx)
		local cross = ax * by - ay * bx
		self:lineTo(t1x, t1y)
		self:arc(cx, cy, r, s0, s1, cross > 0)
	end

	function Canvas:quadraticCurveTo(cpx, cpy, x, y)
		local x0, y0 = lastUser(self)
		if x0 == nil then
			self:moveTo(cpx, cpy)
			x0, y0 = cpx, cpy
		end
		local ddx, ddy = x0 - 2 * cpx + x, y0 - 2 * cpy + y
		local d = sqrt(ddx * ddx + ddy * ddy) * self:scaleFactor()
		local n = math.clamp(ceil(sqrt(d / (4 * TOLERANCE))), 1, 256)
		for i = 1, n do
			local t = i / n
			local u = 1 - t
			self:lineTo(
				u * u * x0 + 2 * u * t * cpx + t * t * x,
				u * u * y0 + 2 * u * t * cpy + t * t * y
			)
		end
	end

	function Canvas:bezierCurveTo(c1x, c1y, c2x, c2y, x, y)
		local x0, y0 = lastUser(self)
		if x0 == nil then
			self:moveTo(c1x, c1y)
			x0, y0 = c1x, c1y
		end
		local d1x, d1y = x0 - 2 * c1x + c2x, y0 - 2 * c1y + c2y
		local d2x, d2y = c1x - 2 * c2x + x, c1y - 2 * c2y + y
		local d = max(sqrt(d1x * d1x + d1y * d1y), sqrt(d2x * d2x + d2y * d2y)) * self:scaleFactor()
		local n = math.clamp(ceil(sqrt(0.75 * d / TOLERANCE)), 1, 256)
		for i = 1, n do
			local t = i / n
			local u = 1 - t
			local a, b, c, e = u * u * u, 3 * u * u * t, 3 * u * t * t, t * t * t
			self:lineTo(a * x0 + b * c1x + c * c2x + e * x, a * y0 + b * c1y + c * c2y + e * y)
		end
	end

	function Canvas:roundRect(x, y, w, h, r, r2, r3, r4)
		if w < 0 then
			x, w = x + w, -w
		end
		if h < 0 then
			y, h = y + h, -h
		end
		local tl, tr, br, bl = fitRadii(w, h, radii(r, r2, r3, r4))
		self:moveTo(x + tl, y)
		self:lineTo(x + w - tr, y)
		if tr > 0 then
			self:arc(x + w - tr, y + tr, tr, -pi / 2, 0)
		end
		self:lineTo(x + w, y + h - br)
		if br > 0 then
			self:arc(x + w - br, y + h - br, br, 0, pi / 2)
		end
		self:lineTo(x + bl, y + h)
		if bl > 0 then
			self:arc(x + bl, y + h - bl, bl, pi / 2, pi)
		end
		self:lineTo(x, y + tl)
		if tl > 0 then
			self:arc(x + tl, y + tl, tl, pi, 3 * pi / 2)
		end
		self:closePath()
	end

	function Canvas:pathPolys(): { { number } }
		local polys = {}
		for _, sp in self.path do
			if #sp.pts >= 6 then
				table.insert(polys, sp.pts)
			end
		end
		return polys
	end

	-- The edge rows a fill or stroke may scan: options.maxEdgeRows, or the default. nil
	-- when the options are bad, which counts an error.
	local function edgeRowsOf(self, what: string, options): number?
		if options == nil then
			return MAX_EDGE_ROWS
		end
		if type(options) ~= "table" then
			self:fail(what .. ": options must be a table, such as { maxEdgeRows = 65536 }")
			return nil
		end
		local v = options.maxEdgeRows
		if v == nil then
			return MAX_EDGE_ROWS
		end
		if type(v) ~= "number" or not (v >= 0) then
			self:fail(what .. ": maxEdgeRows must be a number from 0")
			return nil
		end
		return v
	end

	-- Spans of the shapes, or nothing and an error naming the limit they are past.
	local function scanShapes(self, what: string, polys, rule: string, maxRows: number): boolean
		local ok, why = polySpans(polys, rule, 0, self.h, maxRows)
		if not ok then
			self:fail(`{what}: the path is too complex to draw: {why}`)
			resetSpans()
		end
		return ok
	end

	function Canvas:fillPath(rgb, a, rule, maxRows: number?)
		setWindow(self.w, self.h)
		if
			not scanShapes(
				self,
				"fill",
				self:pathPolys(),
				rule or "nonzero",
				maxRows or MAX_EDGE_ROWS
			)
		then
			return
		end
		self:paint(rgb, a)
	end

	--- fill(rule?, options?) or fill(options): options { maxEdgeRows } replace the default
	--- edge row limit for this call.
	function Canvas:fill(rule, options)
		if type(rule) == "table" then
			rule, options = nil, rule
		end
		local maxRows = edgeRowsOf(self, "fill", options)
		if not maxRows then
			return
		end
		local st = self.state
		self:fillPath(
			st.fill,
			st.fillA,
			if rule == "evenodd" then "evenodd" else "nonzero",
			maxRows
		)
	end

	------------------------------------------------------------------------------
	-- Strokes

	local function signedArea(p): number
		local n = #p // 2
		local s = 0
		for i = 1, n do
			local j = if i == n then 1 else i + 1
			s += p[2 * i - 1] * p[2 * j] - p[2 * j - 1] * p[2 * i]
		end
		return s
	end

	local function positive(p)
		if signedArea(p) < 0 then
			local q = {}
			local n = #p // 2
			for i = n, 1, -1 do
				table.insert(q, p[2 * i - 1])
				table.insert(q, p[2 * i])
			end
			return q
		end
		return p
	end

	local function circlePoly(cx, cy, r)
		local n = arcSegments(r, 2 * pi)
		local p = {}
		for i = 0, n - 1 do
			local t = 2 * pi * i / n
			table.insert(p, cx + r * cos(t))
			table.insert(p, cy + r * sin(t))
		end
		return p
	end

	-- Points in all of a stroke's pieces (sides, joins and caps), on the canvas or off it.
	local MAX_STROKE_POINTS = 65536

	-- What the stroke pieces made so far add up to: their points, and their edges and edge
	-- rows counted as polySpans counts them, so a stroke past a limit stops making pieces
	-- early; pieceWhy is the limit it passed. A piece wholly above or below the canvas has
	-- no edge on its rows, so it is only counted, not made. One wholly left or right of it
	-- changes no pixel, so it is left out of the pieces, but its edges count as if it were
	-- drawn: ROW_DELTA keeps every counted edge by row (+1 on its first row, -1 after its
	-- last) for the limit on edges crossing one row, which polySpans then can't see in full.
	local pieceEdges, pieceRows, pieceMaxRows, pieceW, pieceH = 0, 0, 0, 0, 0
	local piecePoints, pieceWhy, pieceCulled = 0, nil, false
	local ROW_DELTA = {}
	local rowLo, rowHi = 0, 0

	local function countEdges(p): boolean
		local n = #p // 2
		for i = 1, n do
			local j = if i == n then 1 else i + 1
			local y0, y1 = p[2 * i], p[2 * j]
			if y0 ~= y1 then
				if y1 < y0 then
					y0, y1 = y1, y0
				end
				local rs, re = cover(y0, y1)
				rs, re = max(rs, 0), min(re, pieceH)
				if re > rs then
					pieceEdges += 1
					if pieceEdges > MAX_EDGES then
						pieceWhy = `more than {MAX_EDGES} edges`
						return true
					end
					pieceRows += re - rs
					if pieceRows > pieceMaxRows then
						pieceWhy = `its edges cross more than {pieceMaxRows} `
							.. "pixel rows in all (maxEdgeRows)"
						return true
					end
					ROW_DELTA[rs] += 1
					ROW_DELTA[re + 1] -= 1
					if rs < rowLo then
						rowLo = rs
					end
					if re > rowHi then
						rowHi = re
					end
				end
			end
		end
		return false
	end

	local function countPoints(n: number): boolean
		piecePoints += n
		if piecePoints > MAX_STROKE_POINTS then
			pieceWhy = `its outline has more than {MAX_STROKE_POINTS} points`
			return true
		end
		return false
	end

	-- Adds piece p, whose points lie in the box x0, y0 to x1, y1 (NaN when one is NaN).
	-- Returns true when the stroke is past a limit.
	local function addBounded(out, p, x0, y0, x1, y1): boolean
		if countEdges(p) then
			return true
		end
		if x1 < 0 or x0 > pieceW then
			pieceCulled = true
		else
			table.insert(out, p)
		end
		return false
	end

	local function addPiece(out, p): boolean
		local n = #p // 2
		if countPoints(n) then
			return true
		end
		local x0, y0, x1, y1 = math.huge, math.huge, -math.huge, -math.huge
		for i = 1, n do
			local x, y = p[2 * i - 1], p[2 * i]
			if x ~= x or y ~= y then
				x0, y0, x1, y1 = 0 / 0, 0 / 0, 0 / 0, 0 / 0
				break
			end
			if x < x0 then
				x0 = x
			end
			if x > x1 then
				x1 = x
			end
			if y < y0 then
				y0 = y
			end
			if y > y1 then
				y1 = y
			end
		end
		if y1 < 0 or y0 > pieceH then
			return false
		end
		return addBounded(out, p, x0, y0, x1, y1)
	end

	local function addCircle(out, cx: number, cy: number, r: number): boolean
		if countPoints(arcSegments(r, 2 * pi)) then
			return true
		end
		if cy + r < 0 or cy - r > pieceH then
			return false
		end
		return addBounded(out, circlePoly(cx, cy, r), cx - r, cy - r, cx + r, cy + r)
	end

	-- Pieces of a centered stroke of half width hw, all positively oriented so
	-- a nonzero fill of them is their union.

	-- Returns true when it stopped early, past the limits.
	local function strokePieces(
		pts,
		closed: boolean,
		hw: number,
		cap: string,
		join: string,
		miterLimit: number,
		out
	)
		local n = #pts // 2
		local xs, ys = {}, {}
		for i = 1, n do
			xs[i], ys[i] = pts[2 * i - 1], pts[2 * i]
		end
		if closed and n > 1 and xs[1] == xs[n] and ys[1] == ys[n] then
			n -= 1
		end
		if n == 1 then
			if cap == "round" then
				if addCircle(out, xs[1], ys[1], hw) then
					return true
				end
			elseif cap == "square" then
				local x, y = xs[1], ys[1]
				if
					addPiece(
						out,
						{ x - hw, y - hw, x + hw, y - hw, x + hw, y + hw, x - hw, y + hw }
					)
				then
					return true
				end
			end
			return
		end
		local segs = if closed then n else n - 1
		local dirx, diry = {}, {}
		for i = 1, segs do
			local j = if i == n then 1 else i + 1
			local dx, dy = xs[j] - xs[i], ys[j] - ys[i]
			local l = sqrt(dx * dx + dy * dy)
			dirx[i], diry[i] = dx / l, dy / l
		end
		for i = 1, segs do
			local j = if i == n then 1 else i + 1
			local ux, uy = dirx[i], diry[i]
			local nx, ny = -uy * hw, ux * hw
			local x0, y0, x1, y1 = xs[i], ys[i], xs[j], ys[j]
			if not closed and cap == "square" then
				if i == 1 then
					x0, y0 = x0 - ux * hw, y0 - uy * hw
				end
				if i == segs then
					x1, y1 = x1 + ux * hw, y1 + uy * hw
				end
			end
			local reach = abs(ny)
			if max(y0, y1) + reach < 0 or min(y0, y1) - reach > pieceH then
				-- wholly above or below the canvas: counted, not made
				if countPoints(4) then
					return true
				end
			elseif
				addPiece(
					out,
					positive({
						x0 + nx,
						y0 + ny,
						x1 + nx,
						y1 + ny,
						x1 - nx,
						y1 - ny,
						x0 - nx,
						y0 - ny,
					})
				)
			then
				return true
			end
		end
		if not closed and cap == "round" then
			if addCircle(out, xs[1], ys[1], hw) then
				return true
			end
			if addCircle(out, xs[n], ys[n], hw) then
				return true
			end
		end
		-- joins at interior vertices (all vertices when closed)
		local first, last = if closed then 1 else 2, if closed then n else n - 1
		for v = first, last do
			local pi1 = if v == 1 then segs else v - 1 -- incoming segment
			local po = v -- outgoing segment
			if po > segs then
				po = 1
			end
			local ax, ay, bx, by = dirx[pi1], diry[pi1], dirx[po], diry[po]
			local x, y = xs[v], ys[v]
			local cross = ax * by - ay * bx
			if abs(cross) > 1e-9 then
				if join == "round" then
					if addCircle(out, x, y, hw) then
						return true
					end
				else
					local s = if cross > 0 then -1 else 1
					local n1x, n1y = -ay * hw * s, ax * hw * s
					local n2x, n2y = -by * hw * s, bx * hw * s
					-- the miter's tip, when the join has one, and how far the join reaches from the
					-- vertex
					local tipX, tipY
					local reach = hw
					if join == "miter" then
						local cosA = ax * bx + ay * by
						local ratio = 1 / sqrt(max(1e-12, (1 + cosA) / 2))
						if ratio <= miterLimit then
							local mx, my = n1x + n2x, n1y + n2y
							local ml = sqrt(mx * mx + my * my)
							if ml > 1e-9 then
								tipX, tipY = mx / ml * hw * ratio, my / ml * hw * ratio
								reach = max(hw, hw * ratio)
							end
						end
					end
					if y + reach < 0 or y - reach > pieceH then
						if countPoints(if tipX then 4 else 3) then
							return true
						end
					else
						local piece = if tipX
							then { x, y, x + n1x, y + n1y, x + tipX, y + tipY, x + n2x, y + n2y }
							else { x, y, x + n1x, y + n1y, x + n2x, y + n2y }
						if addPiece(out, positive(piece)) then
							return true
						end
					end
				end
			end
		end
	end

	function Canvas:strokePath(rgb, a, maxRows: number?)
		setWindow(self.w, self.h)
		local st = self.state
		local width = st.lineWidth * self:scaleFactor()
		if width <= 1 then
			-- the pixels its lines step through on the canvas, at least one a line, before any
			-- is drawn. A wide line has two edges, so a thin one may take twice the rows.
			local steps, most = 0, 2 * (maxRows or MAX_EDGE_ROWS)
			local right, bottom = self.w - 1, self.h - 1
			for _, sp in self.path do
				local pts = sp.pts
				local n = #pts // 2
				for i = 1, if sp.closed then n else n - 1 do
					local j = i % n
					local ax, ay, bx, by =
						pts[2 * i - 1], pts[2 * i], pts[2 * j + 1], pts[2 * j + 2]
					local w = min(max(ax, bx), right) - max(min(ax, bx), 0)
					local h = min(max(ay, by), bottom) - max(min(ay, by), 0)
					steps += if w >= 0 and h >= 0 then max(w, h) + 1 else 1
				end
			end
			if steps > most then
				self:fail(
					"stroke: the path is too complex to draw: its lines cover more than "
						.. `{most} pixels in all (twice maxEdgeRows)`
				)
				return
			end
			for _, sp in self.path do
				local pts = sp.pts
				local n = #pts // 2
				if n == 1 then
					lineSpans(pts[1], pts[2], pts[1], pts[2])
				end
				for i = 1, n - 1 do
					lineSpans(pts[2 * i - 1], pts[2 * i], pts[2 * i + 1], pts[2 * i + 2], i > 1)
				end
				if sp.closed and n > 2 then
					lineSpans(pts[2 * n - 1], pts[2 * n], pts[1], pts[2], true)
				end
			end
			-- closing segments can revisit the first pixel; drop exact duplicates
			local seen = {}
			local k = 0
			for i = 1, spanCount() do
				local key = SY[i] * 65536 + SX0[i]
				if not seen[key] then
					seen[key] = true
					k += 1
					SY[k], SX0[k], SX1[k] = SY[i], SX0[i], SX1[i]
				end
			end
			setSpanCount(k)
			self:paint(rgb, a)
			return
		end
		local pieces = {}
		maxRows = maxRows or MAX_EDGE_ROWS
		pieceEdges, pieceRows, pieceMaxRows, pieceW, pieceH = 0, 0, maxRows, self.w, self.h
		piecePoints, pieceWhy, pieceCulled = 0, nil, false
		rowLo, rowHi = math.huge, -1
		for y = 0, self.h + 1 do
			ROW_DELTA[y] = 0
		end
		for _, sp in self.path do
			if
				strokePieces(
					sp.pts,
					sp.closed,
					width / 2,
					st.lineCap,
					st.lineJoin,
					st.miterLimit,
					pieces
				)
			then
				break
			end
		end
		if not pieceWhy and pieceCulled then
			-- edges on each row from the first one with an edge to the last, as polySpans counts
			-- them, the left-out pieces' too
			local active = 0
			for y = rowLo, rowHi - 1 do
				active += ROW_DELTA[y]
				if active > MAX_ROW_EDGES then
					pieceWhy = `more than {MAX_ROW_EDGES} edges cross one row`
					break
				end
			end
		end
		if pieceWhy then
			self:fail(`stroke: the path is too complex to draw: {pieceWhy}`)
			resetSpans()
			return
		end
		if not scanShapes(self, "stroke", pieces, "nonzero", maxRows) then
			return
		end
		self:paint(rgb, a)
	end

	--- stroke(options?): options { maxEdgeRows } as for fill.
	function Canvas:stroke(options)
		local maxRows = edgeRowsOf(self, "stroke", options)
		if not maxRows then
			return
		end
		local st = self.state
		self:strokePath(st.stroke, st.strokeA, maxRows)
	end

	return {}
end

return M
