-- Reads every exec gate's outputs after every_gate_fire.luau.
local Y = 3000
local q = compOf(at(100, Y), "sql:query")
local g = compOf(at(220, Y), "sql:get_row")
local s = compOf(at(300, Y), "sql:set_row")
local d = compOf(at(380, Y), "sql:delete_row")
local cr = compOf(at(440, Y), "sql:count_rows")
local hub = compOf(at(0, Y), "sql:database")
local qn = compOf(at(500, Y), "sql:quote_name")
local t1 = compOf(at(20, Y), "sql:table")
local qs = compOf(at(540, Y), "sql:query_simple")
local q1 = compOf(at(600, Y), "sql:query_one")
local qa = compOf(at(660, Y), "sql:query_one_advanced")
local ex = compOf(at(760, Y), "sql:execute")
local tr = compOf(at(100, Y + 100), "sql:trigger")
local function failed(c)
	return " failed " .. tostring(c.Failed)
end
local function mv(c)
	local p = {}
	for k, v in c.value do
		table.insert(p, tostring(k) .. "=" .. tostring(v))
	end
	table.sort(p)
	return table.concat(p, " ")
end
-- the rows that the SQL Trigger's Statement wrote
local newest = {}
local res = Database.attach(hub):exec("SELECT body, at FROM notes WHERE rowid > 300 ORDER BY body")
for _, row in res.values do
	table.insert(newest, `{row[1]} {row[2]}`)
end
return table.concat({
	"hub tables "
		.. tostring(hub.TableCount)
		.. " err '"
		.. hub.Error
		.. "'; scores ready "
		.. tostring(t1.Ready)
		.. " rows "
		.. tostring(t1.RowCount),
	"query err '"
		.. q.Error
		.. "'"
		.. failed(q)
		.. " rows "
		.. tostring(q.RowCount)
		.. " col1 "
		.. table.concat(compOf(at(140, Y), "Array").value, ",")
		.. " row "
		.. mv(compOf(at(160, Y), "MapVar")),
	"get err '" .. g.Error .. "'" .. failed(g) .. " found " .. tostring(g.Found) .. " row " .. mv(
		compOf(at(240, Y), "MapVar")
	),
	"set err '" .. s.Error .. "'" .. failed(s) .. " saved key " .. tostring(s.SavedKey),
	"delete err '" .. d.Error .. "'" .. failed(d) .. " found " .. tostring(d.Found),
	"count err '" .. cr.Error .. "'" .. failed(cr) .. " count " .. tostring(cr.Count),
	"sql query err '"
		.. qs.Error
		.. "'"
		.. failed(qs)
		.. " rows "
		.. tostring(qs.RowCount)
		.. " value "
		.. qs.Value,
	"sql query one err '"
		.. q1.Error
		.. "'"
		.. failed(q1)
		.. " found "
		.. tostring(q1.Found)
		.. " values "
		.. table.concat({ q1.Value1, q1.Value2, q1.Value3, q1.Value4, q1.Value5 }, "|"),
	"sql query one advanced err '" .. qa.Error .. "'" .. failed(qa) .. " found " .. tostring(
		qa.Found
	) .. " value " .. qa.Value .. " row " .. mv(compOf(at(700, Y), "MapVar")),
	"sql execute err '" .. ex.Error .. "'" .. failed(ex) .. " changes " .. tostring(ex.Changes),
	"trigger err '" .. tr.Error .. "'" .. failed(tr) .. " fired " .. table.concat(
		compOf(at(140, Y + 100), "Array").value,
		","
	) .. " rows " .. tostring(tr.Rows) .. " wrote " .. table.concat(newest, "; "),
	"quote name '" .. qn.Identifier .. "' quoted '" .. qn.Quoted .. "' err '" .. qn.Error .. "'",
}, "\n")
