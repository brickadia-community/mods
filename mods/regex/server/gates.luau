--!nonstrict
-- Runs the Regex gates through lib_helpers' gate runner. Each call reads its inputs, calls
-- the Lua API and returns its outputs, plus the Array Var and Map Var writes, which the
-- runner makes on the next tick with the other outputs and Exec Out. A failure writes the
-- outputs' defaults and the reason to Error; exec gates set Failed and fire Exec Out
-- either way.
--
-- Regex time is shared: once settings.tickSeconds of it is spent in a tick, later
-- gates wait for the next tick (pure gates keep their old outputs until then).
--
-- The regex and settings modules are looked up on each call, so a content reload
-- that changes only them takes effect at once.

local Specs = require("../define/gate_specs")
local Regex = require("./regex")

local function settings()
	return require("./settings")
end

local Gates = {}

local MAX_WAITING = 10000

-- from start: lib_helpers' API, its coercions and the gate runner
local Helpers, int, str, kit

-- each returns its outputs by field name, plus a list of { variable, value } writes
local RUN = {}

function RUN.regex_test(c)
	local re = Regex.new(str(c.Pattern), str(c.Flags))
	return { Matched = re:test(str(c.Input)) }
end

function RUN.regex_search(c)
	local re = Regex.new(str(c.Pattern), str(c.Flags))
	return { Index = Regex.search(str(c.Input), re) }
end

function RUN.regex_match(c)
	local groupsVar = kit:var(c, "Groups")
	local namedVar = kit:var(c, "NamedGroups")
	local re = Regex.new(str(c.Pattern), str(c.Flags))
	local s = str(c.Input)
	if re.global or re.sticky then
		re.lastIndex = math.max(int(c.StartIndex), 0)
	end
	local m = re:exec(s)
	local writes = {}
	if not m then
		if groupsVar then
			table.insert(writes, { groupsVar, {} })
		end
		if namedVar then
			table.insert(writes, { namedVar, {} })
		end
		return { Matched = false, Match = "", Index = -1, EndIndex = -1, NextIndex = 0 }, writes
	end
	local len = Regex.length(m[0])
	local last = m.index + len
	if groupsVar then
		local list = table.create(m.n)
		for k = 1, m.n do
			list[k] = m[k] or ""
		end
		table.insert(writes, { groupsVar, list })
	end
	if namedVar then
		local map = {}
		for name, v in m.groups or {} do
			if v ~= nil then
				map[name] = v
			end
		end
		table.insert(writes, { namedVar, map })
	end
	return {
		Matched = true,
		Match = m[0],
		Index = m.index,
		EndIndex = last,
		NextIndex = if len == 0 then last + 1 else last,
	},
		writes
end

function RUN.regex_match_all(c)
	local matchesVar = kit:var(c, "Matches")
	local indicesVar = kit:var(c, "Indices")
	local flags = str(c.Flags)
	if not string.find(flags, "g", 1, true) then
		flags ..= "g"
	end
	local re = Regex.new(str(c.Pattern), flags)
	local group = int(c.Group)
	if group < 0 or group > re.groupCount then
		error(
			Regex.newError(
				"RangeError",
				"Group must be from 0 to " .. re.groupCount .. ", the pattern's group count"
			),
			0
		)
	end
	local s = str(c.Input)
	local texts, starts = {}, {}
	Regex.budget(function()
		for m in Regex.matchAll(s, re) do
			table.insert(texts, m[group] or "")
			table.insert(starts, m.index)
		end
	end)
	local writes = {}
	if matchesVar then
		table.insert(writes, { matchesVar, texts })
	end
	if indicesVar then
		table.insert(writes, { indicesVar, starts })
	end
	return { Count = #texts }, writes
end

local function replacer(name: string)
	return function(c)
		local re = Regex.new(str(c.Pattern), str(c.Flags))
		local out, count = Regex[name](str(c.Input), re, str(c.Replacement))
		return { Output = out, Count = count }
	end
end
RUN.regex_replace = replacer("replace")
RUN.regex_replace_all = replacer("replaceAll")

function RUN.regex_split(c)
	local partsVar = kit:var(c, "Parts")
	local re = Regex.new(str(c.Pattern), str(c.Flags))
	local limit = int(c.Limit)
	local parts = Regex.split(str(c.Input), re, if limit > 0 then limit else nil)
	local list = table.create(parts.n)
	for k = 1, parts.n do
		list[k] = parts[k] or ""
	end
	local writes = {}
	if partsVar then
		table.insert(writes, { partsVar, list })
	end
	return { Count = parts.n }, writes
end

function RUN.regex_escape(c)
	local out = Regex.escape(str(c.Input))
	if #out > Helpers.FIELD_BYTES then
		error(
			Regex.newError("RangeError", "Output longer than " .. Helpers.FIELD_BYTES .. " bytes"),
			0
		)
	end
	return { Output = out }
end

function RUN.regex_check(c)
	return { Valid = true, GroupCount = Regex.check(str(c.Pattern), str(c.Flags)) }
end

-- Each call runs in one budget with the gates' own limits, leaving Regex.limits to the
-- mods that use the Lua API. A string field keeps only its first bytes, so replace
-- output stops there with an error.
local function budgeted(fn)
	return function(c)
		local limits = { steps = settings().steps, outputBytes = Helpers.FIELD_BYTES }
		return Regex.budget(limits, fn, c)
	end
end

function Gates.start(helpers)
	Helpers = helpers
	int, str = Helpers.int, Helpers.str
	local run = {}
	for id, fn in RUN do
		run[id] = budgeted(fn)
	end
	kit = Helpers.gates({
		mod = "regex",
		specs = Specs,
		run = run,
		before = function()
			Regex = require("./regex")
		end,
		tickSeconds = function()
			return settings().tickSeconds
		end,
		maxWaiting = MAX_WAITING,
		name = "Regex",
	})
	kit:start()
end

return Gates
