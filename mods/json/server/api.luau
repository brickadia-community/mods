--!nonstrict
-- The Lua API: json.luau's codec and query.luau's jq functions in one table.
--
-- Every function of the two modules is a real key of this table, so other mods can Wrap it.
-- Each one calls the module's function of the same name when it runs: a content reload of
-- json alone (no loaded mod depends on it) updates a changed module's table in place but
-- doesn't run the modules that require it, and code holding this table still reaches the
-- reloaded functions. The query functions first put the regex API back into query.luau
-- after a reload of it. Other names (Json.null, Json.limits, a function a reload added) are
-- looked up in the two modules on each access. A reload of json while a loaded mod depends
-- on it runs all of its modules again, and the mods that depend on it require the new table.
-- The game freezes this table and its metatable for other mods; its values are functions,
-- not tables, so json.luau's and query.luau's own tables stay unfrozen.

local Json = require("./json")
local Jq = require("./query")

local regex = nil
local Api = {}

-- query.luau, with the regex API put back after a reload of it.
local function query()
	if regex ~= nil and Jq.regex ~= regex then
		Jq.setRegex(regex)
	end
	return Jq
end

function Api.setRegex(api)
	regex = api
	Jq.setRegex(api)
end

for name, v in Jq do
	if type(v) == "function" and Api[name] == nil then
		Api[name] = function(...)
			return query()[name](...)
		end
	end
end

for name, v in Json do
	if type(v) == "function" and Api[name] == nil then
		Api[name] = function(...)
			return Json[name](...)
		end
	end
end

setmetatable(Api, {
	__index = function(_, key)
		local v = query()[key]
		if v == nil then
			v = Json[key]
		end
		return v
	end,
})

return Api
