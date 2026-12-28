--!nonstrict
-- Greedy rectangles of one color over a framebuffer, and the diff between
-- two rectangle sets. A rectangle is { x, y, w, h, rgb } in pixels.

local readu32 = buffer.readu32
local readu8, writeu8 = buffer.readu8, buffer.writeu8

local Mesh = {}

function Mesh.key(x: number, y: number, w: number, h: number): number
	return ((x * 4096 + y) * 4096 + w) * 4096 + h
end

function Mesh.unkey(k: number): (number, number, number, number)
	local h = k % 4096
	k //= 4096
	local w = k % 4096
	k //= 4096
	return k // 4096, k % 4096, w, h
end

-- Each row run of one color extends down while the rows below match. The
-- same image always gives the same rectangles. skip is a color that gets
-- no rectangle (transparent background), or nil. maxW/maxH cap a
-- rectangle's size in pixels. pause, if given, is called after each row
-- and may yield. keep lists rectangles { x, y, w, h } to reuse wherever they
-- are still one color, so a small change to the image only reshapes the
-- rectangles it touches; of two that overlap, one is reused. The rectangles that aren't
-- reused come after those that are, in order of their top row.
function Mesh.greedy(
	fb: buffer,
	w: number,
	h: number,
	maxW: number,
	maxH: number,
	skip: number?,
	pause: (() -> ())?,
	keep: { { number } }?
)
	local used = buffer.create(w * h)
	local out = {}
	if keep then
		for n, r in keep do
			local x0, y0, rw, rh = r[1], r[2], r[3], r[4]
			if x0 + rw <= w and y0 + rh <= h then
				local c = readu32(fb, (y0 * w + x0) * 4)
				local same = c ~= skip
				for yy = y0, y0 + rh - 1 do
					if not same then
						break
					end
					local base = yy * w + x0
					for k = 0, rw - 1 do
						-- bricks can overlap after one was in the way of the display
						if readu32(fb, (base + k) * 4) ~= c or readu8(used, base + k) ~= 0 then
							same = false
							break
						end
					end
				end
				if same then
					for yy = y0, y0 + rh - 1 do
						local base = yy * w + x0
						for k = 0, rw - 1 do
							writeu8(used, base + k, 1)
						end
					end
					table.insert(out, { x0, y0, rw, rh, c })
				end
			end
			if pause and n % 64 == 0 then
				pause()
			end
		end
	end
	for y = 0, h - 1 do
		local row = y * w
		local x = 0
		while x < w do
			local i = row + x
			if readu8(used, i) ~= 0 then
				x += 1
			else
				local c = readu32(fb, i * 4)
				if c == skip then
					x += 1
				else
					local rw = 1
					while
						x + rw < w
						and rw < maxW
						and readu8(used, i + rw) == 0
						and readu32(fb, (i + rw) * 4) == c
					do
						rw += 1
					end
					local rh = 1
					while y + rh < h and rh < maxH do
						local base = (y + rh) * w + x
						local ok = true
						for k = 0, rw - 1 do
							if readu8(used, base + k) ~= 0 or readu32(fb, (base + k) * 4) ~= c then
								ok = false
								break
							end
						end
						if not ok then
							break
						end
						rh += 1
					end
					for yy = y, y + rh - 1 do
						local b = yy * w + x
						for k = 0, rw - 1 do
							writeu8(used, b + k, 1)
						end
					end
					table.insert(out, { x, y, rw, rh, c })
					x += rw
				end
			end
		end
		if pause then
			pause()
		end
	end
	return out
end

-- old: { [key] = { rgb = number, y = number, brick = any } }. Returns
--   keep: the rectangles of rects that need no change (old entries, as is)
--   recolor: { { entry, rgb } } same rectangle, new color
--   delete: { entry } old entries not in rects
--   place: { rect } rectangles with no old entry
function Mesh.diff(old, rects, pause: (() -> ())?)
	local seen = {}
	local recolor, place, delete = {}, {}, {}
	local kept = 0
	for i, r in rects do
		local k = Mesh.key(r[1], r[2], r[3], r[4])
		local e = old[k]
		seen[k] = true
		if e == nil then
			table.insert(place, r)
		elseif e.rgb ~= r[5] then
			table.insert(recolor, { e, r[5] })
		else
			kept += 1
		end
		if pause and i % 1024 == 0 then
			pause()
		end
	end
	local n = 0
	for k, e in old do
		if not seen[k] then
			table.insert(delete, e)
		end
		n += 1
		if pause and n % 1024 == 0 then
			pause()
		end
	end
	return recolor, delete, place, kept
end

-- The entries of old bricks in order of their top row, y, of a picture h rows tall.
function Mesh.byRow(entries, h: number, pause: (() -> ())?)
	local rows = {}
	for n, e in entries do
		local row = rows[e.y]
		if not row then
			row = {}
			rows[e.y] = row
		end
		table.insert(row, e)
		if pause and n % 1024 == 0 then
			pause()
		end
	end
	local out = {}
	for y = 0, h - 1 do
		local row = rows[y]
		if row then
			table.move(row, 1, #row, #out + 1, out)
			if pause then
				pause()
			end
		end
	end
	return out
end

return Mesh
