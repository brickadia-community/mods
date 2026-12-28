--!nonstrict
-- Display manager: builds and keeps each display's pixel or text bricks,
-- presents its canvas, repairs what players change, and gives Lua a handle.

local Raster = require("./raster")
local Mesh = require("./mesh")
local TextEnc = require("./textenc")
local Geom = require("./geom")
local Ops = require("./ops")

local DisplayType = assert(Content.Component.Get("lib_canvas:display"))
local PixelTag = assert(Content.Component.Get("lib_canvas:pixel_tag"))
local DISPLAY_BRICK = assert(Content.BrickAsset.Get("lib_canvas:display_brick"))
local PIXEL = assert(Content.BrickAsset.Get("lib_canvas:pixel"))
local TextDisplay = Component.TextDisplay

local MAX_HALF = 4000
local TILE = 32
local MESH_SLICE = 0.001 -- seconds of meshing a display may use in one turn
local AUDIT_CHECKS = 200 -- helper bricks checked per tick, all displays together
local AUDIT_TILE = 50 -- checks a text tile counts as
local RELAYOUT_SECONDS = 1 -- a display lays itself out again at most this often
-- From the Canvas Limits rule (see rule.luau), read at the start of each tick: seconds of
-- meshing and auditing per tick for all displays, a share of lib_helpers' pool; what all
-- displays together may send players each tick, brick places, deletes and recolors, and
-- bytes of tile text, of which each display gets a share (see tick); and seconds of
-- command running per tick, all displays.
local Rule = require("./rule")
local meshSeconds, brickLimit, textLimit, opsSeconds
local function readLimits()
	local L = Rule()
	meshSeconds, brickLimit, textLimit, opsSeconds =
		L.meshSeconds, L.brickChanges, L.textBytes, L.commandSeconds
end
readLimits()
-- Bricks mode Width and Height at most, for owners lib_helpers calls restricted
local RESTRICTED_BRICKS = 64
local MAX_PENDING = 200000 -- queued command lines per display before old ones are dropped
local POLL = 0.5
local RETRY = 2
local MAX_CONTEXTS = 32 -- writers whose drawing state a display keeps
local OPEN_SECONDS = 2 -- a frame left open this long stops holding presenting back

local M = {}
local states = {} -- [display component] = state
local owned = {} -- [pixel or carrier brick] = state
-- [pixel or carrier brick] = when it was seen, for ones no display placed:
-- a world load, a prefab or a copy brings them in. They're deleted once
-- they have gone unclaimed for STRAY_SECONDS.
local strays = {}
local STRAY_SECONDS = 1

local epoch = os.time() % 1000000
local repairSoon = false
-- this tick's budgets left, and what the display being presented may still use of them
local brickBudget, textBudget = 0, 0
local brickAllow, textAllow = 0, 0

local function textRoom(): number
	return math.min(textBudget, textAllow)
end

local function brickRoom(): number
	return math.min(brickBudget, brickAllow)
end

-- s.sentText and s.sentBricks count what a display has sent, for diagnostics.
local function spendText(s, n: number)
	textBudget -= n
	textAllow -= n
	s.sentText = (s.sentText or 0) + n
end

local function spendBricks(s, n: number)
	brickBudget -= n
	brickAllow -= n
	s.sentBricks = (s.sentBricks or 0) + n
end

-- from M.start: lib_helpers' plain (integer fields read back as their own integer type)
local num
-- from M.start: lib_helpers' shares of the time pool for commands and for meshing and
-- auditing, and its owner checks
local opsShare, meshShare, restricted, ownerOf

-- Seconds of meshing and auditing used this tick, counted here when lib_helpers has no
-- shares to count them.
local meshUsed = 0

local function meshLeft(): number
	if meshShare then
		return meshShare:left()
	end
	return meshSeconds - meshUsed
end

local function meshSpend(seconds: number, s)
	if meshShare then
		meshShare:spend(seconds, s.owner)
	else
		meshUsed += seconds
	end
end

local function ownerIndex(comp): number
	if not ownerOf then
		return 0
	end
	local ok, o = pcall(ownerOf, comp)
	return if ok and type(o) == "number" then o else -1
end

local function rgbColor(rgb: number)
	return ByteColor(rgb // 65536, (rgb // 256) % 256, rgb % 256, 255)
end

local function bgOf(comp): number
	local c = comp.Background
	return c.r * 65536 + c.g * 256 + c.b
end

local function signature(comp): string
	local b = comp.brick
	local h = b.type.halfSize
	local p = b.position
	local font = comp.GlyphFont
	return table.concat({
		tostring(b.grid),
		p.x,
		p.y,
		p.z,
		h.x,
		h.y,
		h.z,
		b.orientation.value,
		tostring(comp.TextMode),
		num(comp.Width),
		num(comp.Height),
		tostring(comp.Flip),
		tostring(comp.MergeBricks),
		tostring(comp.TransparentBackground),
		tostring(comp.TextMaterial),
		if font then font.name else "",
		tostring(b.ownerId),
	}, "|")
end

local function noteError(s, msg: string)
	s.errors = (s.errors or 0) + 1
	s.lastErrorText = msg
	s.outputsStale = true
end

M.noteError = function(s, msg: string)
	noteError(s, msg)
end

-- The last error, taking the canvas's own (a drawing call it refused) when it is newer.
local function lastErrorOf(s): string?
	local cv = s.canvas
	if cv and cv.lastError then
		s.lastErrorText, cv.lastError = cv.lastError, nil
	end
	return s.lastErrorText
end

local function setOutputs(s)
	local comp = s.comp
	if not comp.alive then
		return
	end
	local errors = (s.errors or 0) + (if s.canvas then s.canvas.errors else 0)
	if num(comp.Errors) ~= errors then
		comp.Errors = errors
	end
	local last = lastErrorOf(s) or ""
	if comp.LastError ~= last then
		comp.LastError = last
	end
	local ready = s.L ~= nil and not s.building
	if comp.Ready ~= ready then
		comp.Ready = ready
	end
	if comp.Blocked ~= s.blocked then
		comp.Blocked = s.blocked
	end
	local pw = if s.L then s.L.w else 0
	local ph = if s.L then s.L.h else 0
	if num(comp.PixelWidth) ~= pw then
		comp.PixelWidth = pw
	end
	if num(comp.PixelHeight) ~= ph then
		comp.PixelHeight = ph
	end
	if num(comp.BrickCount) ~= s.count then
		comp.BrickCount = s.count
	end
	if num(comp.Epoch) ~= epoch then
		comp.Epoch = epoch
	end
end

local function ensureCanvas(s)
	local comp = s.comp
	local w, h = num(comp.Width), num(comp.Height)
	if not s.canvas or s.canvas.w ~= w or s.canvas.h ~= h then
		s.canvas = Raster.new(w, h, bgOf(comp))
		-- saved clips and transforms were for the old size: every writer
		-- starts over from the defaults
		s.contexts, s.contextUsed = {}, {}
		s.current = "lua"
	end
	return s.canvas
end

-- What the display shows: the canvas itself, or with Auto Present off a copy of it from the
-- last Present, so a repair or a rebuild doesn't show a frame that isn't finished.
local function frameOf(s)
	return s.frame or s.canvas
end

-- Makes that copy, or drops it when Auto Present is on again. The canvas must exist.
local function keepFrame(s)
	local canvas, frame = s.canvas, s.frame
	if s.comp.AutoPresent then
		s.autoShown = true
		if frame then
			s.frame = nil
			canvas:markDirty(0, 0, canvas.w, canvas.h)
		end
	elseif not frame or frame.w ~= canvas.w or frame.h ~= canvas.h then
		s.frame = Raster.new(canvas.w, canvas.h, canvas.background)
		if s.autoShown then
			-- it was turned off just now: what shows stays
			buffer.copy(s.frame.fb, 0, canvas.fb)
		end
	end
	s.autoShown = s.comp.AutoPresent
end

-- A Present: what was drawn since the last one goes into the copy.
local function takeFrame(s)
	s.presentWanted = false
	local x0, y0, x1, y1 = s.canvas:takeDirty()
	if x0 then
		buffer.copy(s.frame.fb, 0, s.canvas.fb)
		s.frame:markDirty(x0, y0, x1, y1)
	end
end

-- Our own deletes, so their Detached events don't start a repair scan.
local ownDeletes = 0

local function deleteOwned(b)
	owned[b] = nil
	if b.alive then
		ownDeletes += 1
		b:Delete()
	end
end

local function teardown(s)
	s.gen += 1
	for _, e in s.bricks do
		deleteOwned(e.brick)
	end
	for _, b in s.cells do
		deleteOwned(b)
	end
	for _, t in s.tiles do
		deleteOwned(t.brick)
	end
	s.bricks, s.cells, s.tiles = {}, {}, {}
	s.textPending = false
	s.count = 0
	s.L = nil
	s.work = nil
	s.meshing = false
	s.meshCo = nil
	s.building = false
	s.shownColor = nil
	s.rowX0, s.rowX1 = nil, nil
	s.plan = nil
	s.appliedViewer = nil
	s.retryAt = nil
end

-- Pixel and text bricks look and collide like the display brick: its
-- material (glow, metal, glass...), opacity and collision.
local function lookOf(brick)
	return { material = brick.material, alpha = brick.materialAlpha, collision = brick.collision }
end

local function lookKey(look): string
	return tostring(look.material) .. "|" .. tostring(look.alpha) .. "|" .. tostring(look.collision)
end

local function applyLook(b, look)
	if tostring(b.material) ~= tostring(look.material) then
		b.material = look.material
	end
	if b.materialAlpha ~= look.alpha then
		b.materialAlpha = look.alpha
	end
	if tostring(b.collision) ~= tostring(look.collision) then
		b.collision = look.collision
	end
end

local function builderFor(s)
	local disp = s.comp.brick
	local look = s.look or lookOf(disp)
	local b = Builder()
	b.asset = PIXEL
	b.grid = disp.grid
	b.ownerId = disp.ownerId
	b.indestructible = true
	b.collision = look.collision
	b.material = look.material
	b.materialAlpha = look.alpha
	return b
end

-- Bring every helper brick of a display to the display brick's look.
local function restyle(s)
	local look = s.look
	for _, e in s.bricks do
		if e.brick.alive then
			applyLook(e.brick, look)
		end
	end
	for _, b in s.cells do
		if b.alive then
			applyLook(b, look)
		end
	end
	for _, t in s.tiles do
		if t.brick.alive then
			applyLook(t.brick, look)
		end
	end
end

local function placeBox(s, builder, x, y, w, h, rgb)
	local c, half = Geom.rectBox(s.L, x, y, w, h)
	builder.size = Vector3i(half[1], half[2], half[3])
	builder.color = rgbColor(rgb)
	local b = builder:Place(Vector3i(c[1], c[2], c[3]), Enum.Orientation.Z_Positive_0)
	if b then
		owned[b] = s
	end
	return b
end

local function viewerOf(s)
	if s.viewerSet then
		return s.viewer
	end
	local ok, v = pcall(function()
		return s.comp.Viewer
	end)
	return if ok then v else nil
end

local function textFont(comp)
	return comp.GlyphFont or Content.Font.Get("MonaspaceArgon")
end

-- TextDisplay geometry per font, as heightmap2brz calibrated it in-game.
-- Each value is per world unit of pixel size. size is how much of the
-- requested pixel size the font really draws, so the request is scaled up
-- by 1 / size. MonaspaceArgon, measured by eye on 192-unit tiles (32 pixels
-- of 6 units): full size left a gap just under 4 units and 0.96 overlapped by
-- about 4, so it draws 0.98. tall then trims the height alone (the width
-- stretch grows to keep the width): rows overlapped at 1, and 0.999 left a
-- thin gap. heightmap2brz's preset (30/32, width 2.05) overlapped.
-- IosevkaTerm's "█" leaves gaps between pixels. Fonts not listed use
-- MonaspaceArgon's numbers.
local FONT_GEOMETRY = {
	IosevkaTerm = {
		lineHeight = 0.61,
		widthScale = 2.0,
		lineOffset = 0,
		kerning = 0,
		offsetY = -0.2,
		size = 1,
	},
	MonaspaceArgon = {
		lineHeight = 0.61,
		widthScale = 2.0,
		lineOffset = 0,
		kerning = 0,
		offsetY = -0.2,
		size = 0.98,
		tall = 0.9995,
	},
	Orbitron = {
		lineHeight = 0.8,
		widthScale = 1.0,
		lineOffset = -8,
		kerning = -0.2,
		offsetY = -0.1,
		size = 1,
	},
}

-- One text tile: rows of full blocks, one per pixel. du and dv move the text
-- from its cube's grid corner to the exact pixel corner.
local function configureCarrier(s, td, du: number, dv: number)
	local comp = s.comp
	local font = textFont(comp)
	local g = FONT_GEOMETRY[font.name] or FONT_GEOMETRY.MonaspaceArgon
	local p = s.L.p / g.size
	td.font = font
	-- the carrier is turned so its local up is the picture's: see Geom.frame
	td.face = Enum.Direction[s.L.frame.carrierFace]
	td.anchor = Vector2(0, 0)
	-- the carrier cube stands 2 units out from the face: put the text back on it
	td.offset = Vector3(du, g.offsetY * p - dv, -2)
	local tall = g.tall or 1
	td.lineHeight = g.lineHeight * p * tall
	td.widthScale = g.widthScale / tall
	td.kerning = g.kerning * p
	td.lineOffset = g.lineOffset
	td.rotation = 0
	td.skew = 0
	td.outline = Enum.TextOutline.None
	td.outlineWidth = 0
	td.shading = Enum.TextShading.None
	td.scuffWidth = 0
	td.materialSlider = 10
	td.sharpCorners = true
	td.alignToWedge = false
	td.typeface = Enum.TextTypeface.Regular
	td.billboard = Enum.TextFacing.None
	td.material = comp.TextMaterial
	td.overrideColor = true
	td.color = ByteColor(255, 255, 255, 255)
	td.background = false
	td.enabled = true
	pcall(function()
		td.visibleTo = viewerOf(s)
	end)
end

-- The text tiles a layout's carriers show, { x, y, w, h } each, in the order they are built.
local function tilePlan(L)
	local tile = TILE
	while tile > 1 and tile * L.p > 2 * MAX_HALF - 2 do
		tile //= 2
	end
	local plan = {}
	for ty = 0, L.h - 1, tile do
		for tx = 0, L.w - 1, tile do
			table.insert(plan, { tx, ty, math.min(tile, L.w - tx), math.min(tile, L.h - ty) })
		end
	end
	return plan
end

-- Places the carriers still to build while the display's share of the tick's text budget
-- lasts, each showing the canvas as it is then. Returns "done", "wait" (the rest waits for
-- a later tick) or "failed" (a carrier couldn't be placed).
local function buildCarriers(s): string
	local L = s.L
	local canvas = frameOf(s)
	local plan = s.plan
	local builder
	while s.planAt <= #plan do
		local p = plan[s.planAt]
		local tx, ty, tw, th = p[1], p[2], p[3], p[4]
		-- as for presentText: a tile's text takes at least a byte a pixel, and a tile bigger
		-- than the whole budget goes out in a tick of its own
		local room = textRoom()
		if room < tw * th then
			return "wait"
		end
		local text = TextEnc.encodeTile(canvas.fb, canvas.w, tx, ty, tw, th)
		if room < #text and not (#text > textLimit and room == textLimit) then
			return "wait"
		end
		if not builder then
			builder = builderFor(s)
			builder.color = rgbColor(canvas.background)
			builder.visible = false
		end
		local c, half, du, dv = Geom.cornerCube(L, tx, ty)
		builder.size = Vector3i(half[1], half[2], half[3])
		local b = builder:Place(Vector3i(c[1], c[2], c[3]), Enum.Orientation[L.frame.carrier])
		if not b then
			return "failed"
		end
		owned[b] = s
		local td = TextDisplay:Attach(b)
		configureCarrier(s, td, du, dv)
		td.text = text
		spendText(s, #text)
		table.insert(s.tiles, { x = tx, y = ty, w = tw, h = th, brick = b, td = td, text = text })
		s.count += 1
		s.planAt += 1
	end
	return "done"
end

-- Lay the display out again from its brick and settings.
local function relayout(s)
	teardown(s)
	s.needsLayout = false
	s.lastTry = os.clock()
	s.laidOutAt = s.lastTry
	local comp = s.comp
	if not comp.alive then
		return
	end
	local brick = comp.brick
	s.sig = signature(comp)
	s.owner = ownerIndex(comp)
	s.look = lookOf(brick)
	s.lookKey = lookKey(s.look)
	local hs = brick.type.halfSize
	s.blocked = false
	if
		not comp.TextMode
		and (num(comp.Width) > RESTRICTED_BRICKS or num(comp.Height) > RESTRICTED_BRICKS)
		and restricted
		and restricted(comp)
	then
		-- tried again every few seconds, in case the owner gets the permission
		if not s.limited then
			s.limited = true
			noteError(
				s,
				`Bricks mode is at most {RESTRICTED_BRICKS} by {RESTRICTED_BRICKS} for owners `
					.. "without the Bypass Applicator Limits permission; "
					.. "use Text Mode or a smaller Width and Height"
			)
		end
		setOutputs(s)
		return
	end
	s.limited = false
	local L = Geom.layout(
		brick.position,
		{ hs.x, hs.y, hs.z },
		brick.orientation.value,
		num(comp.Width),
		num(comp.Height),
		comp.Flip,
		comp.TextMode
	)
	if not L then
		setOutputs(s)
		return
	end
	local canvas = ensureCanvas(s)
	canvas:setBackground(bgOf(comp))
	keepFrame(s)
	local frame = frameOf(s)
	frame:setBackground(canvas.background)
	-- the sheet must hold nothing but bricks of ours with no live owner
	local mn, mx = Geom.sheetBox(L)
	for _, b in brick.grid:InBox(Vector3i(mn[1], mn[2], mn[3]), Vector3i(mx[1], mx[2], mx[3]), 0) do
		local ours = PixelTag:Get(b) ~= nil
		if ours and owned[b] == nil then
			b:Delete()
		elseif b ~= brick then
			s.blocked = true
		end
	end
	-- worlds saved with an older version also have pixel bricks in front of the sheet
	mn, mx = Geom.sheetBox(L, 2)
	for _, b in brick.grid:InBox(Vector3i(mn[1], mn[2], mn[3]), Vector3i(mx[1], mx[2], mx[3]), 0) do
		if owned[b] == nil and PixelTag:Get(b) ~= nil then
			b:Delete()
		end
	end
	if s.blocked then
		setOutputs(s)
		return
	end
	s.L = L
	s.text = comp.TextMode
	s.merge = comp.MergeBricks
	s.skip = if comp.TransparentBackground then canvas.background else nil
	s.building = true
	if s.text then
		-- the carriers are built over the next ticks (see present), each showing the canvas
		-- as it is when it is built; what is drawn later marks their tiles as usual
		s.plan, s.planAt = tilePlan(L), 1
		frame:takeDirty()
	else
		frame:markDirty(0, 0, frame.w, frame.h)
	end
	s.forcePresent = true
	setOutputs(s)
end

------------------------------------------------------------------------------
-- Present

-- Tiles the dirty rectangle touches are marked pending, and each pending tile is encoded
-- and sent while the display's share of the tick's text budget lasts. Once it runs out,
-- the rest stay pending for the next tick without being encoded; tiles sent already
-- aren't encoded again. A tile bigger than the whole budget goes out in a tick of its own.
local function presentText(s): boolean
	local canvas = frameOf(s)
	local x0, y0, x1, y1 = canvas:takeDirty()
	if not x0 and not s.textPending then
		return true
	end
	local done = true
	for _, t in s.tiles do
		if x0 and t.x < x1 and t.x + t.w > x0 and t.y < y1 and t.y + t.h > y0 then
			t.pending = true
		end
		if t.pending then
			-- once the budget is spent the rest wait; a tile's text takes at least a byte a pixel
			local room = textRoom()
			if not done or room < t.w * t.h then
				done = false
			else
				local text = TextEnc.encodeTile(canvas.fb, canvas.w, t.x, t.y, t.w, t.h)
				if text == t.text then
					t.pending = false
				elseif room < #text and not (#text > textLimit and room == textLimit) then
					done = false
				else
					spendText(s, #text)
					t.text = text
					t.td.text = text
					t.pending = false
				end
			end
		end
	end
	s.textPending = not done
	if not done then
		s.short = true
	end
	return done
end

-- Apply the diff a mesh pass produced: recolors, then the new bricks, each after the old
-- ones in its way are gone. A diff no bigger than a whole tick's budget waits for a tick with
-- room for all of it and goes out in that tick, so clients get the frame at once. A bigger one
-- is spread over ticks and replaces the picture from the top down.
local function applyWork(s)
	local w = s.work
	local recolor, delete, place = w.recolor, w.delete, w.place
	local cost = (#place - w.pi + 1) + (#recolor - w.ri + 1) + (#delete - w.di + 1)
	local room = brickRoom()
	local budget
	if cost <= brickLimit then
		budget = cost
	elseif room >= brickLimit // 4 then
		budget = room
	else
		budget = brickLimit // 4
	end
	if budget > room then
		s.short = true
		return
	end
	local used = 0
	while w.ri <= #recolor and used < budget do
		local rc = recolor[w.ri]
		w.ri += 1
		used += 1
		local e, rgb = rc[1], rc[2]
		e.rgb = rgb
		if e.brick.alive then
			e.brick.color = rgbColor(rgb)
		end
	end
	local builder = if w.pi <= #place then builderFor(s) else nil
	while used < budget do
		local r = place[w.pi]
		local e = delete[w.di]
		if e and (r == nil or e.y < r[2] + r[4]) then
			w.di += 1
			if s.bricks[e.key] == e then
				s.bricks[e.key] = nil
				s.count -= 1
			end
			deleteOwned(e.brick)
		elseif r then
			w.pi += 1
			local b = placeBox(s, builder, r[1], r[2], r[3], r[4], r[5])
			if b then
				local key = Mesh.key(r[1], r[2], r[3], r[4])
				s.bricks[key] = { key = key, y = r[2], rgb = r[5], brick = b }
				s.count += 1
			else
				w.failed += 1
			end
		else
			break
		end
		used += 1
	end
	spendBricks(s, used)
	if w.ri > #recolor and w.pi > #place and w.di > #delete then
		s.work = nil
		s.blocked = w.failed > 0
		if s.blocked then
			-- something is in the way: try the whole picture again later
			s.retryAt = os.clock() + RETRY
		end
		s.building = false
	else
		s.short = true
	end
end

-- when the meshing turn running now ends
local meshDeadline = 0

local function meshPause()
	if os.clock() > meshDeadline then
		coroutine.yield()
	end
end

local function startMesh(s)
	local canvas = frameOf(s)
	canvas:takeDirty()
	local L = s.L
	local snap = buffer.create(canvas.w * canvas.h * 4)
	buffer.copy(snap, 0, canvas.fb)
	local maxW = math.max(1, (2 * MAX_HALF) // L.p)
	local gen = s.gen
	s.meshing = true
	-- the tick resumes it in turns (see runMeshing)
	s.meshCo = coroutine.create(function()
		local ok, err = pcall(function()
			local pause = meshPause
			-- reuse the bricks that still fit, unless that has fragmented the
			-- picture into many more bricks than a fresh mesh needs
			local keep = {}
			for key in s.bricks do
				local x, y, w, h = Mesh.unkey(key)
				table.insert(keep, { x, y, w, h })
			end
			local fresh = Mesh.greedy(snap, canvas.w, canvas.h, maxW, maxW, s.skip, pause)
			local rects = fresh
			if #keep > 0 then
				local sticky =
					Mesh.greedy(snap, canvas.w, canvas.h, maxW, maxW, s.skip, pause, keep)
				if #sticky <= #fresh * 1.3 + 16 then
					rects = sticky
				end
			end
			if s.gen ~= gen then
				return
			end
			local recolor, delete, place = Mesh.diff(s.bricks, rects, pause)
			if s.gen ~= gen then
				return
			end
			s.work = {
				recolor = recolor,
				delete = Mesh.byRow(delete, canvas.h, pause),
				place = place,
				di = 1,
				ri = 1,
				pi = 1,
				failed = 0,
			}
		end)
		if s.gen == gen then
			s.meshing = false
			if not ok then
				-- try the whole picture again shortly
				frameOf(s):markDirty(0, 0, canvas.w, canvas.h)
				s.retryAt = os.clock() + RETRY
			end
		end
		if not ok then
			noteError(s, "mesh: " .. tostring(err))
		end
	end)
end

-- The rows of a one-brick-per-pixel display still to bring up to date: s.rowX0[y] and
-- s.rowX1[y] bound each one's columns, s.rowCount counts them, and s.rowAt is the row to
-- go on from, so a tick that runs out of bricks stops there and the next one resumes.
local function markRows(s, x0: number, y0: number, x1: number, y1: number)
	local rx0, rx1 = s.rowX0, s.rowX1
	for y = y0, y1 - 1 do
		local a = rx0[y]
		if a == nil then
			rx0[y], rx1[y] = x0, x1
			s.rowCount += 1
		else
			if x0 < a then
				rx0[y] = x0
			end
			if x1 > rx1[y] then
				rx1[y] = x1
			end
		end
	end
end

-- One brick per pixel: place, recolor or delete the cells that differ.
local function presentCells(s): boolean
	local canvas = frameOf(s)
	if not s.rowX0 then
		s.rowX0, s.rowX1, s.rowCount, s.rowAt = {}, {}, 0, 0
	end
	local x0, y0, x1, y1 = canvas:takeDirty()
	if x0 then
		markRows(s, x0, y0, x1, y1)
	end
	if s.rowCount == 0 then
		return not s.building
	end
	local w, h = canvas.w, canvas.h
	local rx0, rx1 = s.rowX0, s.rowX1
	local builder
	local fb = canvas.fb
	local skip = s.skip
	local failed = false
	local y = s.rowAt % h
	for _ = 1, h do
		local x = rx0[y]
		if x ~= nil then
			local xe = rx1[y]
			while x < xe and brickRoom() > 0 do
				local i = y * w + x
				local rgb = buffer.readu32(fb, i * 4)
				local cell = s.cells[i]
				local want = rgb ~= skip
				if want and (cell == nil or not cell.alive) then
					spendBricks(s, 1)
					if cell then
						-- a player removed it; the repair pass may not have run yet
						owned[cell] = nil
						s.count -= 1
					end
					builder = builder or builderFor(s)
					local b = placeBox(s, builder, x, y, 1, 1, rgb)
					s.cells[i] = b
					s.shownColor[i] = rgb
					if b then
						s.count += 1
					else
						failed = true
					end
				elseif want and s.shownColor[i] ~= rgb then
					spendBricks(s, 1)
					cell.color = rgbColor(rgb)
					s.shownColor[i] = rgb
				elseif not want and cell then
					spendBricks(s, 1)
					deleteOwned(cell)
					s.cells[i] = nil
					s.shownColor[i] = nil
					s.count -= 1
				end
				x += 1
			end
			if x < xe then
				-- out of bricks: the rest of this row and the rows after it wait
				rx0[y] = x
				break
			end
			rx0[y], rx1[y] = nil, nil
			s.rowCount -= 1
			if s.rowCount == 0 then
				break
			end
		end
		y = (y + 1) % h
	end
	s.rowAt = y
	if failed then
		s.blocked = true
		s.retryAt = os.clock() + RETRY
	end
	if s.rowCount > 0 then
		s.short = true
		return false
	end
	if not failed and s.blocked then
		s.blocked = false
	end
	s.building = false
	return true
end

-- Show the canvas. Returns true once all of it is on the display.
local function present(s): boolean
	if not s.L or not s.canvas then
		return true
	end
	if s.canvas.w ~= s.L.w or s.canvas.h ~= s.L.h then
		-- resized: nothing shows until the display is laid out again
		return false
	end
	if s.retryAt and os.clock() < s.retryAt then
		return false
	end
	s.retryAt = nil
	local frame = frameOf(s)
	local done
	if s.text then
		s.forcePresent = false
		local built = if s.building then buildCarriers(s) else "done"
		if built == "failed" then
			teardown(s)
			s.blocked = true
			done = true
		elseif built == "wait" then
			s.short = true
			done = false
		else
			s.building = false
			done = presentText(s)
		end
	elseif s.merge then
		if s.work then
			applyWork(s)
			done = false
		elseif s.meshing then
			done = false
		elseif frame.dx1 > frame.dx0 or s.forcePresent or s.blocked then
			s.forcePresent = false
			startMesh(s)
			done = false
		else
			done = true
		end
	else
		s.shownColor = s.shownColor or {}
		if s.forcePresent or s.blocked then
			s.forcePresent = false
			frame:markDirty(0, 0, frame.w, frame.h)
		end
		done = presentCells(s)
	end
	setOutputs(s)
	return done
end

------------------------------------------------------------------------------
-- Repair

local function repair()
	repairSoon = false
	for comp, s in states do
		if comp.alive and s.L then
			for key, e in s.bricks do
				if not e.brick.alive then
					owned[e.brick] = nil
					s.bricks[key] = nil
					s.count -= 1
					s.forcePresent = true
				end
			end
			for i, b in s.cells do
				if not b.alive then
					owned[b] = nil
					s.cells[i] = nil
					s.count -= 1
					local frame = frameOf(s)
					local x, y = i % frame.w, i // frame.w
					frame:markDirty(x, y, x + 1, y + 1)
				end
			end
			for _, t in s.tiles do
				if not t.brick.alive then
					s.needsLayout = true
				end
			end
		end
	end
end

local function auditBrick(b, rgb: number, look)
	local want = rgbColor(rgb)
	local c = b.color
	if c.r ~= want.r or c.g ~= want.g or c.b ~= want.b then
		b.color = want
	end
	if not b.visible then
		b.visible = true
	end
	applyLook(b, look)
end

-- Put back the color, material and text players changed on up to budget of a display's
-- helper bricks (a text tile counts as AUDIT_TILE), going on from where its last turn
-- stopped. Returns how many it checked.
local function audit(s, budget: number): number
	if not s.L then
		return 0
	end
	if s.text then
		local n = math.min(#s.tiles, math.max(1, budget // AUDIT_TILE))
		for _ = 1, n do
			s.auditTile = (s.auditTile or 0) % #s.tiles + 1
			local t = s.tiles[s.auditTile]
			local b = t.brick
			if b.alive then
				if t.td.text ~= t.text then
					t.td.text = t.text
				end
				if b.visible then
					b.visible = false
				end
				applyLook(b, s.look)
			end
		end
		return n * AUDIT_TILE
	end
	if not s.merge then
		local npx = s.canvas.w * s.canvas.h
		local n = math.min(budget, npx)
		for _ = 1, n do
			s.auditCell = ((s.auditCell or -1) + 1) % npx
			local b = s.cells[s.auditCell]
			local rgb = s.shownColor and s.shownColor[s.auditCell]
			if b and rgb and b.alive then
				auditBrick(b, rgb, s.look)
			end
		end
		return n
	end
	-- the next brick to check; it may have been replaced since
	local key = s.auditKey
	if key ~= nil and s.bricks[key] == nil then
		key = nil
	end
	if key == nil then
		key = next(s.bricks)
	end
	local n = 0
	while key ~= nil and n < budget do
		local e = s.bricks[key]
		if e.brick.alive then
			auditBrick(e.brick, e.rgb, s.look)
		end
		n += 1
		key = next(s.bricks, key)
	end
	s.auditKey = key
	return n
end

-- the display the audit goes on with next tick
local auditNext = nil

-- AUDIT_CHECKS checks a tick for all displays together, display after display, in the
-- time the mesh share has left.
local function auditAll()
	if next(states) == nil then
		return
	end
	local room = meshLeft()
	if room <= 0 then
		return
	end
	local stop = os.clock() + room
	local comp = auditNext
	if comp == nil or states[comp] == nil then
		comp = next(states)
	end
	local first = comp
	local checks = AUDIT_CHECKS
	repeat
		local s = states[comp]
		if comp.alive then
			local t = os.clock()
			checks -= audit(s, checks)
			meshSpend(os.clock() - t, s)
		end
		comp = next(states, comp) or next(states)
	until checks <= 0 or comp == first or os.clock() > stop
	auditNext = comp
end

------------------------------------------------------------------------------
-- Registry and tick

-- the tick task and the logger, from M.start
local ticker, log
-- numbers displays in the order they were first seen, to break ties in turn order
local serial = 0

local function ensure(comp)
	if ticker then
		-- a content reload that leaves this module unchanged ends its tick task
		ticker:ensure()
	end
	local s = states[comp]
	if s then
		return s
	end
	serial += 1
	s = {
		comp = comp,
		serial = serial,
		owner = ownerIndex(comp),
		gen = 0,
		bricks = {},
		cells = {},
		tiles = {},
		count = 0,
		blocked = false,
		needsLayout = true,
		lastTry = 0,
		lastPoll = 0,
		-- command batches waiting to run, and each sender's drawing state
		inbox = {},
		pendingLines = 0,
		contexts = {},
		contextUsed = {},
		current = "lua",
		open = {},
	}
	states[comp] = s
	ensureCanvas(s)
	-- the handle Canvas gates and other components plug into
	pcall(function()
		comp.Canvas = comp
	end)
	return s
end
M.ensure = ensure

-- [state] = { [context] = handle }. Each handle refers to its state, so a weak key would
-- keep the entry (the game's Luau has no ephemerons): forget drops it instead.
local handles = {}

local function forget(s)
	teardown(s)
	states[s.comp] = nil
	handles[s] = nil
end

-- Switch the canvas to a writer's drawing state.
local function useContext(s, name: string)
	if s.current == name then
		return
	end
	local canvas = ensureCanvas(s)
	s.contexts[s.current] = canvas:context()
	canvas:setContext(s.contexts[name])
	s.current = name
	s.contextUsed[name] = os.clock()
	-- writers that went quiet give their state up past MAX_CONTEXTS
	local count, oldest, oldestAt = 0, nil, math.huge
	for other, at in s.contextUsed do
		count += 1
		if other ~= name and other ~= "lua" and at < oldestAt then
			oldest, oldestAt = other, at
		end
	end
	if count > MAX_CONTEXTS and oldest then
		s.contexts[oldest] = nil
		s.contextUsed[oldest] = nil
	end
end

M.useContext = useContext
M.ensureCanvas = function(s)
	return ensureCanvas(s)
end

-- The display state behind a component wired into a gate's Canvas input, or nil
-- when it isn't a live Canvas Display.
function M.stateOf(comp: any)
	if
		typeof(comp) ~= "ScriptComponent"
		or not comp.alive
		or comp.type.name ~= DisplayType.name
	then
		return nil
	end
	return ensure(comp)
end

-- Queue text written to the Commands field.
local function receive(s, text: string)
	local batches, stray = Ops.batches(text)
	if stray > 0 then
		noteError(s, stray .. " command lines came before a canvas1 header")
	end
	s.lastReceive = os.clock()
	for _, b in batches do
		b.at = 1
		table.insert(s.inbox, b)
		s.pendingLines += #b.lines
	end
	while s.pendingLines > MAX_PENDING and #s.inbox > 1 do
		local old = table.remove(s.inbox, 1)
		s.pendingLines -= #old.lines - old.at + 1
		noteError(
			s,
			"commands arrived faster than they could run; dropped a batch from " .. old.sender
		)
	end
end

-- Whether the canvas is between frames: no writer has run part of a frame
-- whose rest is still to come (s.open, by sender, when its last batch said
-- "more"), and no batch has been run only partway.
local function betweenFrames(s, now: number): boolean
	local b = s.inbox[1]
	if b and b.at > 1 then
		return false
	end
	for sender, at in s.open do
		-- a writer that stopped halfway through a frame stops holding it back
		if now - at > OPEN_SECONDS then
			s.open[sender] = nil
		else
			return false
		end
	end
	return true
end

-- A Present, from a script, a gate, the display's input, or its commands: the picture as it is
-- now, so what is drawn next waits for its own Present, or as it is at the end of the frame
-- another writer is in the middle of.
function M.present(s)
	ensureCanvas(s)
	keepFrame(s)
	if s.frame and betweenFrames(s, os.clock()) then
		takeFrame(s)
	else
		s.presentWanted = true
	end
end

-- The same from a command in the middle of its batch, when only other senders can be in the
-- middle of a frame.
local function presentCommand(s, sender: string)
	keepFrame(s)
	local others = false
	for name in s.open do
		others = others or name ~= sender
	end
	if s.frame and not others then
		takeFrame(s)
	else
		s.presentWanted = true
	end
end

-- Run queued commands until the inbox is empty or the shared deadline
-- passes; the rest waits for the next tick.
local function drain(s, deadline: number)
	local canvas = ensureCanvas(s)
	while #s.inbox > 0 do
		local b = s.inbox[1]
		useContext(s, "mod:" .. b.sender)
		while b.at <= #b.lines do
			if os.clock() > deadline then
				return false
			end
			local line = b.lines[b.at]
			b.at += 1
			s.pendingLines -= 1
			local r, err = Ops.runLine(canvas, line)
			if r == "present" then
				presentCommand(s, b.sender)
			elseif not r then
				noteError(s, b.sender .. ": " .. tostring(err))
			end
		end
		table.remove(s.inbox, 1)
		s.open[b.sender] = if b.more then os.clock() else nil
	end
	useContext(s, "lua")
	return true
end

-- Fields whose change doesn't need the display built again.
local NO_RELAYOUT = {
	Ready = true,
	Blocked = true,
	PixelWidth = true,
	PixelHeight = true,
	BrickCount = true,
	Epoch = true,
	Viewer = true,
	AutoPresent = true,
	Canvas = true,
	Errors = true,
	LastError = true,
	Commands = true,
	Present = true,
	Rebuild = true,
}

local lastViewerCheck = 0
local lastRepair = 0

local function step(comp, s, now, checkViewer)
	if not s.needsLayout and now - s.lastPoll > POLL then
		s.lastPoll = now
		if signature(comp) ~= s.sig then
			s.needsLayout = true
		elseif (s.blocked or s.limited) and not s.L and now - s.lastTry > RETRY then
			s.needsLayout = true
		else
			local look = lookOf(comp.brick)
			local key = lookKey(look)
			if s.L and key ~= s.lookKey then
				s.look, s.lookKey = look, key
				restyle(s)
			end
			local bg = bgOf(comp)
			if s.canvas and bg ~= s.canvas.background then
				s.canvas:setBackground(bg)
				if s.frame then
					s.frame:setBackground(bg)
				end
				if s.skip ~= nil then
					s.skip = bg
				end
			end
		end
	end
	-- at most once every RELAYOUT_SECONDS, however often Rebuild runs or settings change;
	-- until then the display goes on showing frames as it is
	if s.needsLayout and now - (s.laidOutAt or -math.huge) >= RELAYOUT_SECONDS then
		relayout(s)
	end
	if s.L and s.text and checkViewer then
		local v = viewerOf(s)
		if v ~= s.appliedViewer then
			s.appliedViewer = v
			for _, t in s.tiles do
				if t.brick.alive then
					pcall(function()
						t.td.visibleTo = v
					end)
				end
			end
		end
	end
	-- AutoPresent shows each finished frame; otherwise only Present does, which copies the
	-- canvas for the ticks that sending it takes. Only a finished frame is ever shown: a
	-- merge pass already under way works from its own copy, everything else waits for the
	-- frame's end.
	local whole = betweenFrames(s, now)
	if s.canvas then
		keepFrame(s)
	end
	if s.frame and whole and s.presentWanted then
		takeFrame(s)
	end
	if s.work or s.meshing or s.frame then
		present(s)
	elseif whole then
		s.presentWanted = false
		present(s)
	end
	if s.outputsStale then
		s.outputsStale = false
		setOutputs(s)
	end
end

-- Each tick's number. A display's servedAt, drainedAt and meshedAt are the ticks it last had
-- a turn of the brick or text budget, of the command time and of the mesh time; the
-- ownerServed, ownerDrained and ownerMeshed tables, by owner, the ticks one of its displays
-- last had one.
local tickNo = 0
local ownerServed, ownerDrained, ownerMeshed = {}, {}, {}
-- how many owners, and how many displays of each owner, used or wanted budget last tick
local busyOwnersLast, busyByOwnerLast = 1, {}

-- The displays in turn order: owners by the turn they had last, longest ago first, one
-- display of each owner a round, and each owner's displays by the turn they had last. So
-- an owner with many displays holds another owner's display back by at most one turn.
local function turnOrder(list, ownerAt, field: string)
	local groups, owners = {}, {}
	for _, s in list do
		local g = groups[s.owner]
		if not g then
			g = {}
			groups[s.owner] = g
			table.insert(owners, s.owner)
		end
		table.insert(g, s)
	end
	table.sort(owners, function(a, b)
		local x, y = ownerAt[a] or 0, ownerAt[b] or 0
		if x ~= y then
			return x < y
		end
		return a < b
	end)
	local byTurn = function(a, b)
		local x, y = a[field] or 0, b[field] or 0
		if x ~= y then
			return x < y
		end
		return a.serial < b.serial
	end
	local active = {}
	for i, o in owners do
		local g = groups[o]
		table.sort(g, byTurn)
		active[i] = g
	end
	local out = {}
	local round = 1
	while #active > 0 do
		local keep = 0
		for _, g in active do
			local s = g[round]
			if s then
				table.insert(out, s)
				if g[round + 1] then
					keep += 1
					active[keep] = g
				end
			end
		end
		for i = keep + 1, #active do
			active[i] = nil
		end
		round += 1
	end
	return out
end

-- Forget the turns of owners that have no display now.
local function pruneOwners()
	local live = {}
	for _, s in states do
		live[s.owner] = true
	end
	for _, t in { ownerServed, ownerDrained, ownerMeshed, busyByOwnerLast } do
		for o in t do
			if not live[o] then
				t[o] = nil
			end
		end
	end
end

-- Run queued commands in turn order until every inbox is empty or the time is up; the
-- displays that got no time go first next tick.
local function runCommands(now: number)
	local starved = {}
	for comp, s in states do
		if comp.alive and #s.inbox > 0 then
			table.insert(starved, s)
		end
	end
	if #starved == 0 then
		return
	end
	local seconds = opsSeconds
	if opsShare then
		seconds = math.min(seconds, opsShare:left())
	end
	local deadline = now + seconds
	local left = false
	for _, s in turnOrder(starved, ownerDrained, "drainedAt") do
		if os.clock() >= deadline then
			left = true
			break
		end
		local lines, batches = s.pendingLines, #s.inbox
		local t = os.clock()
		local ok, err = pcall(drain, s, deadline)
		if opsShare then
			opsShare:spend(os.clock() - t, s.owner)
		end
		if s.pendingLines < lines or #s.inbox < batches then
			s.drainedAt = tickNo
			ownerDrained[s.owner] = tickNo
		end
		if not ok then
			noteError(s, "commands: " .. tostring(err))
			s.inbox, s.pendingLines, s.open = {}, 0, {}
			useContext(s, "lua")
		elseif #s.inbox > 0 then
			left = true
		end
	end
	if opsShare and not left then
		opsShare:release()
	end
end

-- Resume the displays' mesh passes in turn order while the mesh share has time, each for
-- at most MESH_SLICE. Returns whether every pass has finished or had its turn.
local function runMeshing(list): boolean
	local meshing = {}
	for _, s in list do
		if s.meshCo then
			table.insert(meshing, s)
		end
	end
	local all = true
	for _, s in turnOrder(meshing, ownerMeshed, "meshedAt") do
		local room = meshLeft()
		if room <= 0 then
			all = false
			break
		end
		local co = s.meshCo
		meshDeadline = os.clock() + math.min(MESH_SLICE, room)
		local t = os.clock()
		local ok, err = coroutine.resume(co)
		meshSpend(os.clock() - t, s)
		s.meshedAt = tickNo
		ownerMeshed[s.owner] = tickNo
		if not ok then
			noteError(s, "mesh: " .. tostring(err))
			s.meshing = false
		end
		if coroutine.status(co) == "dead" and s.meshCo == co then
			s.meshCo = nil
		end
	end
	return all
end

local function tick()
	tickNo += 1
	readLimits()
	brickBudget, textBudget = brickLimit, textLimit
	meshUsed = 0
	local now = os.clock()
	-- commands first, all displays sharing one time budget, which is also a share of
	-- lib_helpers' pool for all mods
	runCommands(now)
	if repairSoon or now - lastRepair > 5 then
		-- the periodic pass also catches deletes the event count missed
		lastRepair = now
		ownDeletes = 0
		repair()
		pruneOwners()
	end
	if next(strays) then
		for b, seen in strays do
			if now - seen >= STRAY_SECONDS then
				strays[b] = nil
				if owned[b] == nil then
					deleteOwned(b)
				end
			end
		end
	end
	local checkViewer = now - lastViewerCheck > 0.25
	if checkViewer then
		lastViewerCheck = now
	end
	-- Brick and text budgets: of the displays that want one (text displays the text budget,
	-- brick displays the brick budget), the first in turn order goes first and may use all
	-- of it; each one after it may use an equal share (split between the owners that were
	-- busy last tick, and each owner's part between its displays that were); and what is left
	-- at the end goes to the displays still waiting, in the same order. So a few busy
	-- displays can't hold the others back, and every owner gets the whole budget now and then.
	local list, gone = {}, {}
	for comp, s in states do
		table.insert(if comp.alive then list else gone, s)
	end
	for _, s in gone do
		forget(s)
	end
	local function shares(o): (number, number)
		local part = busyOwnersLast * math.max(1, busyByOwnerLast[o] or 1)
		return textLimit // part, brickLimit // part
	end
	local firstText, firstBricks = true, true
	local busyOwners, busyBy = 0, {}
	local waiting = {}
	for _, s in turnOrder(list, ownerServed, "servedAt") do
		local o = s.owner
		local textShare, brickShare = shares(o)
		textAllow = if firstText then math.huge else textShare
		brickAllow = if firstBricks then math.huge else brickShare
		local text, bricks = textBudget, brickBudget
		s.short = false
		local ok, err = pcall(step, s.comp, s, now, checkViewer)
		if not ok then
			log("display error: " .. tostring(err))
		end
		if s.short or textBudget < text or brickBudget < bricks then
			if not busyBy[o] then
				busyBy[o] = 0
				busyOwners += 1
			end
			busyBy[o] += 1
			if (s.text and firstText) or (not s.text and firstBricks) then
				if s.text then
					firstText = false
				else
					firstBricks = false
				end
				s.servedAt = tickNo
				ownerServed[o] = tickNo
			end
			if s.short then
				table.insert(waiting, s)
			end
		end
	end
	for _, s in waiting do
		if textBudget <= 0 and brickBudget <= 0 then
			break
		end
		if s.comp.alive then
			textAllow, brickAllow = math.huge, math.huge
			local text, bricks = textBudget, brickBudget
			s.short = false
			local ok, err = pcall(present, s)
			if not ok then
				log("display error: " .. tostring(err))
			end
			-- more than a share counts as a turn
			local textShare, brickShare = shares(s.owner)
			if text - textBudget > textShare or bricks - brickBudget > brickShare then
				s.servedAt = tickNo
				ownerServed[s.owner] = tickNo
			end
		end
	end
	busyOwnersLast, busyByOwnerLast = math.max(1, busyOwners), busyBy
	-- then meshing, and the audit in what time the mesh share has left
	local meshed = runMeshing(list)
	if meshed then
		auditAll()
	end
	if meshShare and meshed then
		meshShare:release()
	end
end

function M.start(helpers)
	num = helpers.plain
	log = helpers.logger()
	if helpers.share and helpers.restricted then
		opsShare = helpers.share("lib_canvas:commands", {
			seconds = function()
				return opsSeconds
			end,
		})
		meshShare = helpers.share("lib_canvas:mesh", {
			seconds = function()
				return meshSeconds
			end,
		})
		restricted, ownerOf = helpers.restricted, helpers.ownerOf
	end
	ticker = helpers.ticker(tick, {
		onError = function(err)
			log("tick error: " .. tostring(err))
		end,
	})
	DisplayType.Attached:Observe(function(ev)
		-- a brick placed and deleted in one tick arrives with nothing left
		if ev.component and ev.component.alive then
			ensure(ev.component)
		end
	end)
	DisplayType.Changed:Observe(function(ev)
		-- a change can arrive after the brick is gone
		if not (ev.component and ev.component.alive) then
			return
		end
		local s = ensure(ev.component)
		if ev.field == "Commands" then
			local text = ev.component.Commands
			if text ~= "" then
				ev.component.Commands = ""
				receive(s, text)
			end
		elseif ev.field == "Background" then
			s.lastPoll = 0
		elseif ev.field == "AutoPresent" then
			if s.canvas then
				keepFrame(s)
			end
		elseif not NO_RELAYOUT[ev.field] then
			s.needsLayout = true
		end
	end)
	DisplayType.Execute:Intercept(function(ev)
		local comp = ev.component
		local s = ensure(comp)
		if comp.Rebuild then
			s.needsLayout = true
		end
		if comp.Present then
			M.present(s)
		end
	end)
	local function onHelperGone()
		if ownDeletes > 0 then
			ownDeletes -= 1
		else
			repairSoon = true
		end
	end
	PixelTag.Detached:Observe(onHelperGone)
	local function onHelperAdded(ev)
		local b = ev.brick
		if b and b.alive and owned[b] == nil then
			strays[b] = os.clock()
		end
	end
	PixelTag.Attached:Observe(onHelperAdded)
	ticker:start()
end

------------------------------------------------------------------------------
-- World to screen

-- Where a world-space ray (origin and direction) meets the display's picture, in canvas
-- pixels from its top-left corner, and whether it hits the picture; see Geom.toScreen.
-- No hit while the display isn't laid out.
function M.worldToScreen(s, origin: Vector3, direction: Vector3): (number, number, boolean)
	local L = s.L
	if not L or not s.comp.alive then
		return 0, 0, false
	end
	local grid = s.comp.brick.grid
	local o = grid:ToLocal(origin)
	local d = grid:ToLocalVector(direction)
	return Geom.toScreen(L, { o.x, o.y, o.z }, { d.x, d.y, d.z })
end

------------------------------------------------------------------------------
-- Lua handle

local CANVAS_METHODS = {}
for name in Ops.METHODS do
	CANVAS_METHODS[name] = true
end
CANVAS_METHODS.measureText = true
CANVAS_METHODS.getPixel = true

local Handle = {}
local handleMethods = {}
local READ_ONLY

for name in CANVAS_METHODS do
	handleMethods[name] = function(self, ...)
		local s = rawget(self, "_s")
		local canvas = ensureCanvas(s)
		useContext(s, rawget(self, "_ctx"))
		return canvas[name](canvas, ...)
	end
end

function handleMethods:present()
	M.present(rawget(self, "_s"))
end

-- Sets the Background setting from any color the drawing calls take.
function handleMethods:setBackground(color)
	local rgb = Raster.parseColor(color)
	if not rgb then
		error("lib_canvas: not a color: " .. tostring(color), 2)
	end
	rawget(self, "_s").comp.Background = rgbColor(rgb)
end

-- Sets Width and Height, rounded down and clamped to 1 to 256.
function handleMethods:resize(width: number, height: number)
	local comp = rawget(self, "_s").comp
	comp.Width = math.clamp(math.floor(width), 1, 256)
	comp.Height = math.clamp(math.floor(height), 1, 256)
end

-- Yields until the display is ready. False when it is deleted or timeout seconds
-- (default 10) pass first.
function handleMethods:waitReady(timeout: number?): boolean
	local s = rawget(self, "_s")
	local stop = os.clock() + (timeout or 10)
	while s.comp.alive and not (s.L ~= nil and not s.building) do
		if os.clock() > stop then
			return false
		end
		task.wait()
	end
	return s.comp.alive
end

-- Why nothing shows, in a sentence, or "ok".
function handleMethods:diagnose(): string
	local s = rawget(self, "_s")
	local comp = s.comp
	if not comp.alive then
		return "the display was deleted"
	end
	if s.blocked then
		return "something is in front of the display: bricks there keep it from building"
	end
	if not (s.L ~= nil and not s.building) then
		if num(comp.PixelWidth) == 0 then
			return "the display brick is too small for its Width and Height"
		end
		return "the display is still building"
	end
	local errors = (s.errors or 0) + ensureCanvas(s).errors
	if errors > 0 then
		return errors .. " commands failed; the last: " .. tostring(lastErrorOf(s))
	end
	if not comp.AutoPresent then
		return "ok (Auto Present is off: call d:present() to show frames)"
	end
	return "ok"
end

-- Where a world-space ray meets the picture: x and y in canvas pixels, and whether it hits.
function handleMethods:worldToScreen(origin: Vector3, direction: Vector3): (number, number, boolean)
	if typeof(origin) ~= "Vector3" or typeof(direction) ~= "Vector3" then
		error("lib_canvas: worldToScreen takes an origin and a direction Vector3", 2)
	end
	return M.worldToScreen(rawget(self, "_s"), origin, direction)
end

function handleMethods:destroy()
	local s = rawget(self, "_s")
	local brick = s.comp.alive and s.comp.brick
	forget(s)
	if brick and brick.alive then
		brick:Delete()
	end
end

function handleMethods:rebuild()
	rawget(self, "_s").needsLayout = true
end

Handle.__index = function(self, k)
	local m = handleMethods[k]
	if m then
		return m
	end
	local s = rawget(self, "_s")
	if k == "width" then
		return ensureCanvas(s).w
	elseif k == "height" then
		return ensureCanvas(s).h
	elseif k == "ready" then
		return s.L ~= nil and not s.building
	elseif k == "blocked" then
		return s.blocked
	elseif k == "viewer" then
		return viewerOf(s)
	elseif k == "brick" then
		return s.comp.brick
	elseif k == "component" then
		return s.comp
	elseif k == "errors" then
		return (s.errors or 0) + ensureCanvas(s).errors
	elseif k == "lastError" then
		return lastErrorOf(s)
	elseif k == "alive" then
		return s.comp.alive
	end
	useContext(s, rawget(self, "_ctx"))
	return ensureCanvas(s):get(k)
end

Handle.__newindex = function(self, k, v)
	local s = rawget(self, "_s")
	if k == "viewer" then
		-- nil hands the choice back to the Viewer wire
		s.viewerSet = v ~= nil
		s.viewer = v
		return
	end
	if READ_ONLY[k] then
		error("lib_canvas: display property " .. tostring(k) .. " is read-only", 2)
	end
	useContext(s, rawget(self, "_ctx"))
	if not ensureCanvas(s):set(k, v) then
		error("lib_canvas: unknown display property " .. tostring(k), 2)
	end
end

READ_ONLY = {
	width = true,
	height = true,
	ready = true,
	blocked = true,
	brick = true,
	component = true,
	errors = true,
	lastError = true,
	alive = true,
}

-- The handle for a display brick (or its component), or nil. It draws in the drawing
-- state named context (default "lua", shared by this mod's scripts).
function M.Get(target, context: string?)
	local comp = target
	if typeof(target) == "Brick" then
		comp = DisplayType:Get(target)
	end
	if not comp or not comp.alive then
		return nil
	end
	local s = ensure(comp)
	local ctx = context or "lua"
	local byContext = handles[s]
	if not byContext then
		byContext = {}
		handles[s] = byContext
	end
	local h = byContext[ctx]
	if not h then
		h = setmetatable({ _s = s, _ctx = ctx }, Handle)
		byContext[ctx] = h
	end
	return h
end

-- Place a display brick and return its handle, or nil when the spot is
-- taken. opts: position (Vector3i, grid units; required), grid, size
-- (Vector3i half size, default 128 x 2 x 72), orientation, ownerId, color,
-- mode ("text" or "bricks"), width, height, background, merge,
-- transparentBackground, flip.
function M.Create(opts)
	local b = Builder()
	b.asset = DISPLAY_BRICK
	b.grid = opts.grid or Game.globalGrid
	b.size = opts.size or Vector3i(128, 2, 72)
	b.ownerId = opts.ownerId or 0
	b.color = opts.color or ByteColor(40, 44, 52, 255)
	local brick = b:Place(opts.position, opts.orientation or Enum.Orientation.Z_Positive_0)
	if not brick then
		return nil
	end
	local comp = DisplayType:Get(brick)
	if opts.mode then
		comp.TextMode = opts.mode ~= "bricks"
	end
	if opts.width then
		comp.Width = opts.width
	end
	if opts.height then
		comp.Height = opts.height
	end
	if opts.background then
		local rgb = Raster.parseColor(opts.background)
		if rgb then
			comp.Background = rgbColor(rgb)
		end
	end
	if opts.merge ~= nil then
		comp.MergeBricks = opts.merge
	end
	if opts.transparentBackground ~= nil then
		comp.TransparentBackground = opts.transparentBackground
	end
	if opts.flip ~= nil then
		comp.Flip = opts.flip
	end
	return M.Get(comp)
end

-- For the test harness.
function M.debugState(handle)
	return rawget(handle, "_s")
end

return M
