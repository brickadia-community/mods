--!nonstrict
-- Components that may be gone: reading them without raising, and a map keyed by component
-- that drops the entries of deleted ones by itself.

local Handle = require("./handle")

local Components = {}

local function readAlive(c)
	return c.alive
end

local function readType(c)
	return tostring(c.type.name)
end

-- Whether c is a component (or brick) that still exists. Anything that can't tell, nil and
-- plain values included, gives false.
function Components.alive(c): boolean
	local ok, a = pcall(readAlive, c)
	return ok and a == true
end
local alive = Components.alive

-- The type name of component c, such as "MapVar" or "my_mod:my_gate", or nil when it can't
-- be read. A deleted component tests false, so it is checked with typeof as well.
function Components.typeName(c): string?
	if c == nil or typeof(c) == "nil" then
		return nil
	end
	local ok, name = pcall(readType, c)
	return if ok then name else nil
end

-- The game's Luau has no ephemerons: in a weak-keyed table, an entry whose value refers to
-- its key never goes by itself. A component map holds its entries strongly and sweeps them
-- instead: after about as many new entries as it held at the last sweep, it drops the
-- entries of components that are gone, so a sweep costs a constant amount per entry made.
-- Keys that aren't game objects (Lua tables, say) are never dropped by a sweep.
local Map = {}
Map.__index = Map

-- what a map's handle shows, besides iteration
local MAP_NAMES = { "get", "set", "take", "sweep", "count", "clear" }

export type Options = {
	onDrop: ((key: any, value: any) -> ())?,
	sweepAfter: number?,
}

local SWEEP_AFTER = 64

function Components.map(options: Options?)
	local first = if options and options.sweepAfter then options.sweepAfter else SWEEP_AFTER
	return Handle.of(
		setmetatable({
			entries = {},
			n = 0,
			made = 0,
			sweepAt = first,
			least = first,
			onDrop = options and options.onDrop,
		}, Map),
		MAP_NAMES
	)
end

function Map:get(c)
	return self.entries[c]
end

-- Keeps value for c; nil drops the entry.
function Map:set(c, value)
	local entries = self.entries
	local had = entries[c] ~= nil
	if value == nil then
		if had then
			entries[c] = nil
			self.n -= 1
		end
		return
	end
	entries[c] = value
	if not had then
		self.n += 1
		self.made += 1
		if self.made >= self.sweepAt then
			self:sweep()
		end
	end
end

-- Drops the entry for c and returns its value.
function Map:take(c)
	local v = self.entries[c]
	if v ~= nil then
		self.entries[c] = nil
		self.n -= 1
	end
	return v
end

local function gone(key): boolean
	return type(key) == "userdata" and not alive(key)
end

-- Drops the entries of components that are gone, calling onDrop(key, value) for each, and
-- returns how many entries are left. When onDrop raises, the other entries still get their
-- call, and then the first error goes on.
function Map:sweep(): number
	local entries, onDrop = self.entries, self.onDrop
	local left = 0
	local dropped = nil
	for k, v in entries do
		if gone(k) then
			dropped = dropped or {}
			table.insert(dropped, { k, v })
		else
			left += 1
		end
	end
	-- the map is up to date before onDrop runs, which may change it
	for _, pair in dropped or {} do
		entries[pair[1]] = nil
	end
	self.n = left
	self.made = 0
	self.sweepAt = math.max(self.least, left)
	if onDrop then
		local failed, reason = false, nil
		for _, pair in dropped or {} do
			local ok, err = pcall(onDrop, pair[1], pair[2])
			if not ok and not failed then
				failed, reason = true, err
			end
		end
		if failed then
			error(reason, 0)
		end
	end
	return self.n
end

function Map:count(): number
	return self.n
end

function Map:clear()
	table.clear(self.entries)
	self.n, self.made = 0, 0
end

-- for key, value in map do
function Map:__iter()
	return next, self.entries
end

return Components
