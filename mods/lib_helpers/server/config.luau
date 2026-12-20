--!nonstrict
-- The settings as the other modules read them, in one place. The ones a host would change
-- come from the Luau Helpers Limits rule (see ../define/limits_rule.luau): its values while a
-- host has added it in Edit Game, else its defaults. The others are fixed here.

local Rule = require("./rule")
local LimitsRule = require("../define/limits_rule")

local Config = {}

local MB = 1024 * 1024

local readRule = Rule.reader("lib_helpers:limits", LimitsRule.fields)

-- the settings from the rule's values, in the units the code works in
local function fromRule(r: { [string]: any })
	return {
		-- Seconds of gate and background work all the mods together may use in one tick.
		-- Each mod also keeps its own limit; time one mod leaves unused goes to the others,
		-- and mods that had to wait in the tick before go first.
		serverSeconds = r.gateMs / 1000,

		-- Whether the limits for restricted owners apply: lower caps in some gates and the
		-- memory quotas below. A restricted owner is one without the Bypass Applicator Limits
		-- permission, or not online. PUBLIC bricks are never restricted, but their gates
		-- share one memory quota, publicBytes.
		enforceLimits = r.enforceLimits,

		-- Bytes of memory the gates of one restricted owner may hold, across all mods.
		ownerBytes = r.ownerMegabytes * MB,

		-- Bytes of memory the gates of PUBLIC bricks may hold, across all mods. Scripts and
		-- players allowed to paste without ownership all share that one owner, so it is
		-- capped like one restricted owner.
		publicBytes = r.publicMegabytes * MB,

		-- Bytes of memory the gates of all restricted owners, and PUBLIC, together may hold.
		serverBytes = r.serverMegabytes * MB,
	}
end

-- the settings that no rule sets
local FIXED = {
	-- The permission that makes an owner unrestricted.
	bypassPermission = "BR.Permission.BuildLimitBypass.Applicator",

	-- Per mod and per owner: the most exec gates that may wait for time at once, and the
	-- most runs that finish later (kit:later) that may work at once. A mod can set its own.
	ownerWaiting = 512,
	ownerRunning = 16,

	-- Per mod and per owner: the most pure gates that may wait for time at once. More of
	-- that owner's fail until one of their inputs changes again.
	ownerPureWaiting = 10000,
}

local function merged(r: { [string]: any })
	local out = fromRule(r)
	for k, v in FIXED do
		out[k] = v
	end
	return table.freeze(out)
end

local defaults = {}
for _, f in LimitsRule.fields do
	defaults[f.name] = f.default
end

-- every setting's value while no rule is added
Config.DEFAULTS = merged(defaults)

local lastRule, current = nil, Config.DEFAULTS

-- For tests: a table that stands in for the settings.
Config.override = nil :: { [string]: any }?

-- The settings table: the rule's values, looked up at most every half second.
function Config.get()
	if Config.override then
		return Config.override
	end
	local r = readRule()
	if r ~= lastRule then
		lastRule = r
		current = merged(r)
	end
	return current
end

-- Looks the rule up at once, so the next Config.get gives its values.
function Config.refresh()
	readRule(true)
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
