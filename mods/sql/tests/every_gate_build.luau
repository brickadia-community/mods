-- Places one of every sql gate, wired to Map Vars and Array Vars, and fills two tables
-- through the Lua API. every_gate_print.luau fingerprints the result.
local Y = 3000
for _, b in grid:InBox(Vector3i(-50, Y - 20, Z - 50), Vector3i(800, Y + 200, Z + 50), 0) do
	b:Delete()
end
local hub = compOf(place("sql:database_gate", 0, Y), "sql:database")
hub.Label = "ExampleBase"
local tabs = {}
for k, name in { "scores", "notes" } do
	local tg = compOf(place("sql:table_gate", 20 * k, Y), "sql:table")
	local m = compOf(place("B_1x1_Gate_Variable_Map", 20 * k, Y + 10), "MapVar")
	m.value = {}
	tg.TableName = name
	wire(hub, "database", tg, "Database")
	wire(m, "mapVarRef", tg, "Storage")
	tabs[name] = tg
end
-- fill through the Lua API on the same Map Vars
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
db:exec(
	"CREATE TABLE scores (id INTEGER PRIMARY KEY, "
		.. "name TEXT NOT NULL UNIQUE, points INTEGER DEFAULT 0)"
)
db:exec("CREATE INDEX scores_points ON scores (points)")
db:exec("CREATE TABLE notes (body TEXT, at REAL)")
for i = 1, 300 do
	db:exec(
		"INSERT INTO scores (name, points) VALUES (?, ?)",
		{ "ExamplePlayer" .. i, integer.create(i % 17) }
	)
	db:exec("INSERT INTO notes VALUES (?, ?)", { "note, " .. i .. " it's 50%", i / 4 })
end
local q = compOf(place("sql:query_gate", 100, Y), "sql:query")
q.SQL = "SELECT name, points FROM scores WHERE points > ? ORDER BY points DESC, id LIMIT 5"
local pa = compOf(place("B_1x1_Gate_Variable_Array", 120, Y), "Array")
pa.value = {
	15i,
}
local c1 = compOf(place("B_1x1_Gate_Variable_Array", 140, Y), "Array")
local rq = compOf(place("B_1x1_Gate_Variable_Map", 160, Y), "MapVar")
wire(hub, "database", q, "Database")
wire(pa, "arrayVarRef", q, "Parameters")
wire(c1, "arrayVarRef", q, "Column1")
wire(rq, "mapVarRef", q, "Row")
trigger(q, 180, Y)
local g = compOf(place("sql:get_row_gate", 220, Y), "sql:get_row")
g.Key = 7i
local rg = compOf(place("B_1x1_Gate_Variable_Map", 240, Y), "MapVar")
wire(tabs.scores, "Table", g, "Table")
wire(rg, "mapVarRef", g, "Row")
trigger(g, 260, Y)
local s = compOf(place("sql:set_row_gate", 300, Y), "sql:set_row")
local rs = compOf(place("B_1x1_Gate_Variable_Map", 320, Y), "MapVar")
rs.value = { name = "ExamplePlayerNew", points = "99" }
wire(tabs.scores, "Table", s, "Table")
wire(rs, "mapVarRef", s, "Row")
trigger(s, 340, Y)
local d = compOf(place("sql:delete_row_gate", 380, Y), "sql:delete_row")
d.Key = 3i
wire(tabs.scores, "Table", d, "Table")
trigger(d, 400, Y)
local cr = compOf(place("sql:count_rows_gate", 440, Y), "sql:count_rows")
cr.Where = "points >= 10"
wire(tabs.scores, "Table", cr, "Table")
trigger(cr, 460, Y)
local qn = compOf(place("sql:quote_name_gate", 500, Y), "sql:quote_name")
qn.Identifier = 'my "table"'
local qs = compOf(place("sql:query_simple_gate", 540, Y), "sql:query_simple")
qs.SQL = "SELECT name, points FROM scores WHERE points > ? ORDER BY points DESC, id"
qs.Param1 = "14"
wire(hub, "database", qs, "Database")
trigger(qs, 560, Y)
local q1 = compOf(place("sql:query_one_gate", 600, Y), "sql:query_one")
q1.SQL = "SELECT id, name, points, NULL FROM scores WHERE name = ?"
q1.Param1 = "ExamplePlayer5"
wire(hub, "database", q1, "Database")
trigger(q1, 620, Y)
local qa = compOf(place("sql:query_one_advanced_gate", 660, Y), "sql:query_one_advanced")
qa.SQL = "SELECT * FROM scores WHERE points = :p ORDER BY id LIMIT 1"
local na = compOf(place("B_1x1_Gate_Variable_Map", 680, Y), "MapVar")
na.value = {
	p = 3i,
}
local ra = compOf(place("B_1x1_Gate_Variable_Map", 700, Y), "MapVar")
wire(hub, "database", qa, "Database")
wire(na, "mapVarRef", qa, "NamedParameters")
wire(ra, "mapVarRef", qa, "Row")
trigger(qa, 720, Y)
local ex = compOf(place("sql:execute_gate", 760, Y), "sql:execute")
ex.SQL = "UPDATE scores SET points = points + ? WHERE name = ?"
ex.Param1 = "1"
ex.Param2 = "ExamplePlayer9"
wire(hub, "database", ex, "Database")
trigger(ex, 780, Y)
local tr = compOf(place("sql:trigger_gate", 100, Y + 100), "sql:trigger")
tr.Table = "scores"
tr.OnDelete = false
tr.Columns = "points, name"
tr.Statement = "INSERT INTO notes VALUES (:event || ' ' || :new_name, :new_points)"
wire(hub, "database", tr, "Database")
local ev = compOf(place("B_1x1_Gate_Variable_Array", 140, Y + 100), "Array")
ev.value = { "" }
local push = compOf(place("B_1x1_Gate_Exec_ArrayVar_Push", 120, Y + 100), "ArrayVarPush")
wire(tr, "ExecOut", push, "exec")
wire(tr, "Event", push, "value")
wire(ev, "arrayVarRef", push, "arrayVarRef")
return "built"
