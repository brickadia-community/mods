--!nonstrict
-- A result as one line of text, for comparing runs: the error, or changes, last insert id,
-- columns and tagged values.
return function(Database, ok, res)
	if not ok then
		return "error " .. tostring(res)
	end
	local NULL = Database.NULL
	local parts = { "changes " .. res.changes, "last " .. tostring(res.lastInsertId) }
	if res.columns then
		table.insert(parts, "columns " .. table.concat(res.columns, "\31"))
		for _, row in res.data do
			local f = {}
			for k = 1, #res.columns do
				f[k] = Database.encodeValue(row[k])
			end
			table.insert(parts, table.concat(f, ","))
		end
	end
	return table.concat(parts, "\n")
end
