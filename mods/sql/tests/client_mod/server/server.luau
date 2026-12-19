--!nonstrict

local Sql = require("@sql/server/api")
local encode = require("./encode")

local Client = assert(Content.Component.Get("sql_test:client"))

Client.Execute:Intercept(function(ev)
	local c = ev.component
	if not c.Exec then
		return
	end
	task.defer(function()
		local db, why = Sql.attach(c.Target)
		if not db then
			c.Result = "error " .. why
			c.ExecOut = true
			return
		end
		local params = {}
		local p = c.Parameters
		if p ~= nil and Sql.typeName(p) == "ArrayVar" then
			for i, v in p.value do
				params[i] = v
			end
		end
		c.Result = encode(Sql, db:try(c.SQL, params))
		c.ExecOut = true
	end)
end)
