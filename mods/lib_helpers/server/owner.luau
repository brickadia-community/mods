--!nonstrict
-- Who owns a gate, and whether the owner is restricted. The owner is the brick's index in
-- the world's owner table (0 is PUBLIC), read on every call: it is cheap, and a brick's
-- owner can change. Whether an owner is restricted is remembered for a few seconds.

local Config = require("./config")

local Owner = {}

-- the owner of a component that has no brick, such as a stand-in in a test
Owner.NONE = -1

local REMEMBER = 5 -- seconds a restricted answer is kept

local function read(c): number
	return c.brick.ownerId
end

-- The owner table index of c's brick: 0 for PUBLIC, NONE when it can't be read.
function Owner.of(c): number
	local ok, id = pcall(read, c)
	if ok and type(id) == "number" then
		return id
	end
	return Owner.NONE
end

-- known, owner index -> { at = os.clock(), value = restricted }, and count, how many it holds
local K = { known = {}, count = 0 }

-- For tests: a function(ownerId) -> restricted that replaces the lookup, and whether the
-- limits apply (nil: the enforceLimits setting).
Owner.lookup = nil :: ((number) -> boolean)?
Owner.enforce = nil :: boolean?

function Owner.enforced(): boolean
	if Owner.enforce ~= nil then
		return Owner.enforce
	end
	return Config.value("enforceLimits") == true
end

local function lookup(id: number): boolean
	if Owner.lookup then
		return Owner.lookup(id) == true
	end
	local entry = Game.BrickOwner(id)
	if not entry then
		return true
	end
	local userId = entry.userId
	for _, p in Game.Players() do
		if p.userId == userId then
			return not p:HasPermission(Config.value("bypassPermission"))
		end
	end
	return true
end

-- Whether an owner is restricted: limits apply, and the owner is offline or online without
-- the bypass permission. PUBLIC (0) is restricted only with countPublic: scripts and players
-- allowed to paste without ownership all share it, so a cap per owner counts it as one
-- restricted owner. Errors in the lookup count as restricted.
function Owner.restrictedId(id: number, countPublic: boolean?): boolean
	if not Owner.enforced() then
		return false
	end
	if id == 0 then
		return countPublic == true
	end
	local now = os.clock()
	local k = K.known[id]
	if k and now - k.at < REMEMBER then
		return k.value
	end
	local ok, value = pcall(lookup, id)
	value = not ok or value
	if not k then
		K.count += 1
		if K.count > 4096 then
			table.clear(K.known)
			K.count = 1
		end
	end
	K.known[id] = { at = now, value = value }
	return value
end

export type Options = {
	-- whether PUBLIC (owner 0) counts as restricted while limits apply (default false)
	countPublic: boolean?,
}

-- The owner index of x: x itself when it is a number, else the owner of component x.
local function idOf(x): number
	local t = typeof(x)
	if t == "number" then
		return x
	elseif t == "integer" then
		return integer.tonumber(x)
	end
	return Owner.of(x)
end

local function countsPublic(options: Options?): boolean
	return type(options) == "table" and options.countPublic == true
end

-- Whether x, a component or an owner index, has a restricted owner.
function Owner.restricted(x, options: Options?): boolean
	return Owner.restrictedId(idOf(x), countsPublic(options))
end

-- restricted when x's owner (x is a component or an owner index) is restricted, else
-- normal: the limits for a run of a gate.
function Owner.limitFor(x, normal: any, restricted: any, options: Options?): any
	if Owner.restrictedId(idOf(x), countsPublic(options)) then
		return restricted
	end
	return normal
end

-- Forgets the remembered answers (after a permission change, or in tests).
function Owner.forget()
	table.clear(K.known)
	K.count = 0
end

-- A name for an owner, for reports.
function Owner.name(id: number): string
	if id == Owner.NONE then
		return "no brick"
	end
	local ok, entry = pcall(Game.BrickOwner, id)
	if ok and entry then
		local name = entry.displayName
		if name == nil or name == "" then
			name = entry.userName
		end
		return `{name} ({id})`
	end
	return `owner {id}`
end

return Owner
