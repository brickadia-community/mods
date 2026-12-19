--!nonstrict
-- Read-only views of API tables. freeze(t) returns a table that reads through to t, and to
-- read-only views of the tables inside it, but refuses every write; t itself stays as it
-- was, so the mod that owns it can still change it. Iteration and # work on the view.
-- Functions and values that aren't plain tables pass through as they are; a table with a
-- metatable is viewed too, except for its metatable.

local Freeze = {}

-- view -> the table it shows, and table -> its view
local source = setmetatable({}, { __mode = "k" })
local views = setmetatable({}, { __mode = "kv" })

local view

local function wrap(v)
	if type(v) == "table" and not table.isfrozen(v) then
		return view(v)
	end
	return v
end

function view(t)
	if source[t] then
		return t
	end
	local existing = views[t]
	if existing then
		return existing
	end
	local mt = {
		__index = function(_, k)
			return wrap(t[k])
		end,
		__newindex = function(_, k)
			error(`{tostring(k)} is read-only`, 2)
		end,
		__iter = function()
			local k = nil
			return function()
				local v
				k, v = next(t, k)
				if k == nil then
					return nil
				end
				return k, wrap(v)
			end
		end,
		__len = function()
			return #t
		end,
	}
	local proxy = setmetatable({}, mt)
	-- table.freeze refuses a protected metatable, so the protection comes after it
	table.freeze(proxy)
	mt.__metatable = "read-only"
	source[proxy] = t
	views[t] = proxy
	return proxy
end

-- A read-only view of t. Frozen tables and other values are returned as they are.
function Freeze.freeze(t)
	return wrap(t)
end

return Freeze
