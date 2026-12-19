--!nonstrict
-- The settings as the other modules read them, each with its value here, in one place.

local Config = {}

-- every setting's value
Config.DEFAULTS = table.freeze({
	-- Seconds of gate and background work all the mods together may use in one tick. Each
	-- mod also keeps its own limit; time one mod leaves unused goes to the others, and mods
	-- that had to wait in the tick before go first.
	serverSeconds = 0.006,

	-- Whether the limits for restricted owners apply: lower caps in some gates and the
	-- memory quotas below. A restricted owner is one without the Bypass Applicator Limits
	-- permission, or not online. PUBLIC bricks are never restricted, but their gates share
	-- one memory quota, publicBytes.
	enforceLimits = false,

	-- The permission that makes an owner unrestricted.
	bypassPermission = "BR.Permission.BuildLimitBypass.Applicator",

	-- Bytes of memory the gates of one restricted owner may hold, across all mods.
	ownerBytes = 32 * 1024 * 1024,

	-- Bytes of memory the gates of PUBLIC bricks may hold, across all mods. Scripts and
	-- players allowed to paste without ownership all share that one owner, so it is capped
	-- like one restricted owner.
	publicBytes = 32 * 1024 * 1024,

	-- Bytes of memory the gates of all restricted owners, and PUBLIC, together may hold.
	serverBytes = 512 * 1024 * 1024,

	-- Per mod and per owner: the most exec gates that may wait for time at once, and the
	-- most runs that finish later (kit:later) that may work at once. A mod can set its own.
	ownerWaiting = 512,
	ownerRunning = 16,

	-- Per mod and per owner: the most pure gates that may wait for time at once. More of that
	-- owner's fail until one of their inputs changes again.
	ownerPureWaiting = 10000,
})

-- For tests: a table that stands in for the settings.
Config.override = nil :: { [string]: any }?

-- The settings table.
function Config.get()
	return Config.override or Config.DEFAULTS
end

-- Setting name as a number, or its default when it isn't one.
function Config.number(name: string): number
	local v = Config.get()[name]
	if typeof(v) == "integer" then
		v = integer.tonumber(v)
	end
	if type(v) == "number" and v == v then
		return v
	end
	return Config.DEFAULTS[name]
end

-- Setting name, or its default when it is nil.
function Config.value(name: string): any
	local v = Config.get()[name]
	if v == nil then
		return Config.DEFAULTS[name]
	end
	return v
end

-- Setting name as a value of its default's type (an integer as a plain number, never NaN),
-- or its default when it is another type or nil. A setting without a default reads as it is.
function Config.setting(name: string): any
	local d = Config.DEFAULTS[name]
	if d == nil then
		return Config.get()[name]
	end
	if type(d) == "number" then
		return Config.number(name)
	end
	local v = Config.get()[name]
	if type(v) == type(d) then
		return v
	end
	return d
end

return Config
