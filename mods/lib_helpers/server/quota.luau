--!nonstrict
-- Memory quotas per owner. A mod charges a gate for the bytes it holds for it (a run's
-- input and output, a variable's digits) and releases them when it lets them go. The
-- charges of restricted owners count against settings.ownerBytes per owner and
-- settings.serverBytes for them all; other owners' charges are only counted. While limits
-- apply, PUBLIC (owner 0, shared by scripts and by players allowed to paste without
-- ownership) counts as one restricted owner with settings.publicBytes. A gate that is
-- removed gets its charges released by a sweep that runs a little once per tick, and over
-- every gate when a charge doesn't fit.

local Budget = require("./budget")
local Config = require("./config")
local Handle = require("./handle")
local Owner = require("./owner")

local Quota = {}
Quota.__index = Quota

local SWEEP = 64 -- entries the sweep checks for removed gates each tick

-- ledger: component -> { [mod] = { bytes, owner, restricted } }
-- ownerRestricted, ownerAll: owner -> bytes charged while restricted, and all bytes charged
-- restrictedTotal, allTotal: the same over every owner
-- cursor: where the sweep goes on; sweptFrame: the tick it last ran in
local L = {
	ledger = {},
	ownerRestricted = {},
	ownerAll = {},
	restrictedTotal = 0,
	allTotal = 0,
	cursor = nil,
	sweptFrame = nil,
}
local ledger, ownerRestricted, ownerAll = L.ledger, L.ownerRestricted, L.ownerAll

local function add(entry, sign: number)
	local b = entry.bytes * sign
	ownerAll[entry.owner] = (ownerAll[entry.owner] or 0) + b
	L.allTotal += b
	if entry.restricted then
		ownerRestricted[entry.owner] = (ownerRestricted[entry.owner] or 0) + b
		L.restrictedTotal += b
	end
	if ownerAll[entry.owner] == 0 then
		ownerAll[entry.owner] = nil
		ownerRestricted[entry.owner] = nil
	end
end

local function dropAll(c)
	local mods = ledger[c]
	if not mods then
		return
	end
	for _, entry in mods do
		add(entry, -1)
	end
	ledger[c] = nil
end

local function readAlive(c)
	return c.alive
end

local function gone(c): boolean
	local ok, alive = pcall(readAlive, c)
	return ok and alive == false
end

-- Releases the charges of up to n removed gates, going on from where it stopped.
local function sweep(n: number)
	local k = L.cursor
	if k ~= nil and ledger[k] == nil then
		k = nil
	end
	local dead = nil
	for _ = 1, n do
		k = next(ledger, k)
		if k == nil then
			break
		end
		if gone(k) then
			dead = dead or {}
			table.insert(dead, k)
		end
	end
	L.cursor = k
	if dead then
		for _, c in dead do
			dropAll(c)
		end
	end
end

-- The quota of one mod: its charges are its own, so mods don't release each other's. A
-- handle, so a holder can't change which mod's charges it acts on.
function Quota.forMod(mod: string)
	return Handle.of(setmetatable({ mod = mod }, Quota), { "set", "charge", "release", "used" })
end

local function fits(owner: number, extra: number): (boolean, string?)
	local per = Config.number(if owner == 0 then "publicBytes" else "ownerBytes")
	local all = Config.number("serverBytes")
	if (ownerRestricted[owner] or 0) + extra > per then
		if owner == 0 then
			return false,
				"Over the memory quota: "
					.. `PUBLIC's gates may hold {math.floor(per / 1048576)} MB in all`
		end
		return false,
			"Over the memory quota: "
				.. `one owner's gates may hold {math.floor(per / 1048576)} MB in all`
	end
	if L.restrictedTotal + extra > all then
		local mb = math.floor(all / 1048576)
		return false, `Over the memory quota: all owners' gates together may hold {mb} MB`
	end
	return true, nil
end

-- Sets c's charge for this mod to bytes. Returns true, or false and the reason when the
-- owner is restricted and the increase doesn't fit (the old charge then stays).
function Quota:set(c, bytes: number): (boolean, string?)
	local f = Budget.frame()
	if L.sweptFrame ~= f then
		L.sweptFrame = f
		sweep(SWEEP)
	end
	bytes = if type(bytes) == "number" and bytes > 0 then math.floor(bytes) else 0
	local mods = ledger[c]
	local entry = mods and mods[self.mod]
	local owner = Owner.of(c)
	local restricted = Owner.restrictedId(owner, true)
	local old = if entry
			and entry.owner == owner
			and entry.restricted == restricted
		then entry.bytes
		else 0
	if restricted and bytes > old then
		local ok, why = fits(owner, bytes - old)
		if not ok then
			-- removed gates may hold the room it needs
			Quota.sweepAll()
			mods = ledger[c]
			entry = mods and mods[self.mod]
			old = if entry
					and entry.owner == owner
					and entry.restricted == restricted
				then entry.bytes
				else 0
			ok, why = fits(owner, bytes - old)
			if not ok then
				return false, why
			end
		end
	end
	if entry then
		add(entry, -1)
		mods[self.mod] = nil
	end
	if bytes > 0 then
		if not mods then
			mods = {}
			ledger[c] = mods
		end
		entry = { bytes = bytes, owner = owner, restricted = restricted }
		mods[self.mod] = entry
		add(entry, 1)
	elseif mods and next(mods) == nil then
		ledger[c] = nil
	end
	return true, nil
end

-- Adds bytes to c's charge for this mod; false and the reason when it doesn't fit.
function Quota:charge(c, bytes: number): (boolean, string?)
	return self:set(c, self:used(c) + (if type(bytes) == "number" and bytes > 0 then bytes else 0))
end

-- Releases bytes of c's charge for this mod, or all of it.
function Quota:release(c, bytes: number?)
	if bytes == nil then
		self:set(c, 0)
	else
		self:set(c, math.max(0, self:used(c) - bytes))
	end
end

-- c's charge for this mod.
function Quota:used(c): number
	local mods = ledger[c]
	local entry = mods and mods[self.mod]
	return if entry then entry.bytes else 0
end

-- Bytes charged to an owner (all of them, and those charged while restricted), and the
-- totals over every owner.
function Quota.owner(owner: number): (number, number)
	return ownerAll[owner] or 0, ownerRestricted[owner] or 0
end

function Quota.totals(): (number, number)
	return L.allTotal, L.restrictedTotal
end

-- Releases the charges of every removed gate now.
function Quota.sweepAll()
	local dead = {}
	for c in ledger do
		if gone(c) then
			table.insert(dead, c)
		end
	end
	for _, c in dead do
		dropAll(c)
	end
	L.cursor = nil
end

return Quota
