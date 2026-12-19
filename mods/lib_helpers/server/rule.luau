--!nonstrict
-- Reads a game rule's values (see ../define/rules.luau): the fields of the game mode's rule
-- while a host has added it in Edit Game, else the fields' defaults. The rule is looked up
-- at most every half second, so a change in Edit Game takes effect within that time without
-- every caller paying for the lookup.

local Rule = {}

local REREAD = 0.5 -- seconds between lookups of the rule

-- v as a number when it is one (an integer as a plain number), never NaN
local function number(v): number?
	if typeof(v) == "integer" then
		v = integer.tonumber(v)
	end
	if type(v) == "number" and v == v then
		return v
	end
	return nil
end

-- the game mode's rule of type id, or nil when it isn't added or id isn't a rule type
local function find(id: string)
	local ruleType = Content.GameRule.Get(id)
	return ruleType and GameMode.FindRule(ruleType)
end

local function field(rule, name: string)
	return rule[name]
end

-- The value of each field by name: the rule's, when it is added and its value has the
-- default's type, else the default.
local function read(id: string, fields)
	local ok, rule = pcall(find, id)
	local out = {}
	for _, f in fields do
		local v
		if ok and rule then
			local got, raw = pcall(field, rule, f.name)
			if got then
				if type(f.default) == "number" then
					v = number(raw)
				elseif typeof(raw) == typeof(f.default) then
					v = raw
				end
			end
		end
		if v == nil then
			v = f.default
		end
		out[f.name] = v
	end
	return table.freeze(out)
end

-- A function that returns the values of the rule id (such as "my_mod:limits") for fields, a
-- list of { name, default }. It returns the same table until the next lookup; reader(true)
-- looks the rule up at once.
function Rule.reader(id: string, fields: { any }): (fresh: boolean?) -> { [string]: any }
	local values, readAt = nil, -math.huge
	return function(fresh: boolean?)
		local now = os.clock()
		if fresh or values == nil or now - readAt > REREAD then
			values = read(id, fields)
			readAt = now
		end
		return values
	end
end

return Rule
