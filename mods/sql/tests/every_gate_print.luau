-- A fingerprint of every gate, its settings and wired inputs, and every table's rows.
local Y = 3000
local function posOf(c)
	if c == nil then
		return "-"
	end
	local ok, p = pcall(function()
		return c.brick.position
	end)
	return if ok then tostring(p) else "?"
end
local lines = {}
local FIELDS = {
	["sql:database"] = { "Label" },
	["sql:table"] = { "TableName", "Database", "Storage" },
	["sql:query"] = {
		"SQL",
		"Database",
		"Parameters",
		"NamedParameters",
		"Column1",
		"Column2",
		"Column3",
		"Column4",
		"Row",
	},
	["sql:get_row"] = { "Table", "Key", "Row" },
	["sql:set_row"] = { "Table", "Key", "Row" },
	["sql:delete_row"] = { "Table", "Key" },
	["sql:count_rows"] = { "Table", "Where" },
	["sql:quote_name"] = { "Identifier", "Quoted" },
	["sql:query_simple"] = {
		"SQL",
		"Database",
		"Param1",
		"Param2",
		"Param3",
		"Param4",
		"Param5",
		"Param6",
		"Param7",
		"Param8",
	},
	["sql:query_one"] = {
		"SQL",
		"Database",
		"Param1",
		"Param2",
		"Param3",
		"Param4",
		"Param5",
		"Param6",
		"Param7",
		"Param8",
	},
	["sql:query_one_advanced"] = { "SQL", "Database", "Parameters", "NamedParameters", "Row" },
	["sql:trigger"] = {
		"Database",
		"Table",
		"OnInsert",
		"OnUpdate",
		"OnDelete",
		"Columns",
		"Statement",
		"Event",
		"Rows",
		"Error",
	},
	["sql:execute"] = {
		"SQL",
		"Database",
		"Param1",
		"Param2",
		"Param3",
		"Param4",
		"Param5",
		"Param6",
		"Param7",
		"Param8",
	},
}
local gates, wires = 0, 0
local bricks = grid:InBox(Vector3i(-50, Y - 20, Z - 50), Vector3i(800, Y + 200, Z + 50), 0)
for _, b in bricks do
	for _, c in b.components do
		local t = tostring(c.type.name)
		local f = FIELDS[t]
		if f then
			gates += 1
			local parts = { t, posOf(c) }
			for _, name in f do
				local v = c[name]
				local kind = typeof(v)
				if
					kind == "string"
					or kind == "integer"
					or kind == "number"
					or kind == "boolean"
				then
					table.insert(parts, name .. "=" .. tostring(v))
				else
					if v ~= nil then
						wires += 1
					end
					table.insert(parts, name .. "@" .. posOf(v))
				end
			end
			table.insert(lines, table.concat(parts, " "))
		elseif t == "MapVar" or t == "ArrayVar" then
			local n = 0
			for _ in c.value do
				n += 1
			end
			table.insert(lines, t .. " " .. posOf(c) .. " entries " .. n)
		end
	end
end
table.sort(lines)
-- rows, through the Lua API
local slots = {}
for k, name in { "scores", "notes" } do
	table.insert(
		slots,
		{ storage = Database.mapStorage(compOf(at(20 * k, Y + 10), "MapVar")), name = name }
	)
end
local db = Database.new({
	slots = function()
		return slots
	end,
})
for _, name in { "scores", "notes" } do
	local res = db:exec("SELECT rowid, * FROM " .. name .. " ORDER BY rowid")
	local parts = {}
	for _, row in res.values do
		local f = {}
		for k, v in row do
			f[k] = Database.encodeValue(v)
		end
		table.insert(parts, table.concat(f, ","))
	end
	local s = table.concat(parts, "\n")
	local h = 2166136261
	for k = 1, #s do
		h = bit32.bxor(h, string.byte(s, k))
		h = (h * 16777619) % 4294967296
	end
	table.insert(lines, string.format("table %s rows %d hash %08x", name, #res.values, h))
end
table.insert(lines, 1, string.format("gates %d wired inputs %d bricks %d", gates, wires, #bricks))
return table.concat(lines, "\n")
