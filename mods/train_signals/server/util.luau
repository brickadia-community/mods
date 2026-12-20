--!nonstrict
-- Small helpers the other modules share: field reads and writes that never raise, a
-- gate's cached outputs, the tick length, and a union-find.

local Util = {}

-- Module-level functions for pcall, so a read or write in pcall makes no closure.
local function getField(c, name: string)
	return c[name]
end
local function setField(c, name: string, v)
	c[name] = v
end
Util.getField = getField
Util.setField = setField

-- c[name], or nil when reading it raises.
function Util.field(c, name: string)
	local ok, v = pcall(getField, c, name)
	return if ok then v else nil
end

-- Writes c[name] = v; a write that raises is dropped.
function Util.write(c, name: string, v)
	pcall(setField, c, name, v)
end

-- Writes output name of gate record r (its component r.c) when it differs from what r last
-- wrote there (kept in r.shown).
function Util.show(r, name: string, value)
	local shown = r.shown
	if shown[name] == value then
		return
	end
	shown[name] = value
	pcall(setField, r.c, name, value)
end

-- The length of a game tick in seconds, averaged over the ticks Util.markTick saw.
local tickSeconds = 1 / 30
local lastTick = nil

-- Counts a tick: call once at the start of each.
function Util.markTick()
	local now = os.clock()
	if lastTick then
		local d = now - lastTick
		if d > 0 and d < 1 then
			tickSeconds = tickSeconds * 0.95 + d * 0.05
		end
	end
	lastTick = now
end

function Util.tickSeconds(): number
	return tickSeconds
end

-- x rounded down to a tenth.
function Util.tenths(x: number): number
	return math.floor(x * 10) / 10
end

-- A union-find over tables with a number field key (default "id"): find(x) gives the root
-- of x's set, and union(p, q) joins two sets under the root with the lower key. Paths are
-- compressed.
function Util.unionFind(key: string?)
	local k = key or "id"
	local parent = {}
	local function find(x)
		local r = x
		while parent[r] do
			r = parent[r]
		end
		while parent[x] and parent[x] ~= r do
			local up = parent[x]
			parent[x] = r
			x = up
		end
		return r
	end
	local function union(p, q)
		local rp, rq = find(p), find(q)
		if rp ~= rq then
			if rp[k] < rq[k] then
				parent[rq] = rp
			else
				parent[rp] = rq
			end
		end
	end
	return find, union
end

return Util
