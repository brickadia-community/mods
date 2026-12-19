-- Gate QA for SQL Quote Name and quoted names through every row gate: hostile names are
-- quoted by the gate, compared with Database.quoteName, then each name that fits is used
-- for CREATE TABLE, INSERT and SELECT through a Query gate, and Get Row, Set Row, Count
-- Rows and Delete Row on its Table gate. Also checks NULL vectors and colors in Column
-- arrays, and how soon an idle Table gate sees an outside write. Sets the global NQ.
local Y = 5000
for _, b in grid:InBox(Vector3i(-50, Y - 20, Z - 50), Vector3i(900, Y + 800, Z + 50), 0) do
	b:Delete()
end
NQ = Test.checks(math.huge)
local check, note = NQ.check, NQ.note

local hub = compOf(place("sql:database_gate", 0, Y), "sql:database")
local q = compOf(place("sql:query_gate", 20, Y), "sql:query")
local pa = compOf(place("B_1x1_Gate_Variable_Array", 40, Y), "Array")
local c1 = compOf(place("B_1x1_Gate_Variable_Array", 60, Y), "Array")
local c2 = compOf(place("B_1x1_Gate_Variable_Array", 80, Y), "Array")
wire(hub, "database", q, "Database")
wire(pa, "arrayVarRef", q, "Parameters")
wire(c1, "arrayVarRef", q, "Column1")
wire(c2, "arrayVarRef", q, "Column2")
local tq = trigger(q, 100, Y)
local qn = compOf(place("sql:quote_name_gate", 140, Y), "sql:quote_name")

local function sql(text)
	q.SQL = text
	return fireGate(q, tq)
end

local function rig(k, name)
	local y = Y + 40 * k
	local tg, m = tableGate(hub, 0, y, name)
	local r = { tg = tg, m = m }
	r.g = compOf(place("sql:get_row_gate", 40, y), "sql:get_row")
	r.gm = compOf(place("B_1x1_Gate_Variable_Map", 40, y + 10), "MapVar")
	wire(tg, "Table", r.g, "Table")
	wire(r.gm, "mapVarRef", r.g, "Row")
	r.gt = trigger(r.g, 60, y)
	r.s = compOf(place("sql:set_row_gate", 100, y), "sql:set_row")
	r.sm = compOf(place("B_1x1_Gate_Variable_Map", 100, y + 10), "MapVar")
	wire(tg, "Table", r.s, "Table")
	wire(r.sm, "mapVarRef", r.s, "Row")
	r.st = trigger(r.s, 120, y)
	r.d = compOf(place("sql:delete_row_gate", 160, y), "sql:delete_row")
	wire(tg, "Table", r.d, "Table")
	r.dt = trigger(r.d, 180, y)
	r.c = compOf(place("sql:count_rows_gate", 220, y), "sql:count_rows")
	wire(tg, "Table", r.c, "Table")
	r.ct = trigger(r.c, 240, y)
	return r
end

local names = {
	'my "table"',
	'x" = 0 WHERE 1=1 --',
	"back`tick",
	"[brackets]",
	"a]b",
	'""',
	"",
	string.rep("n", 32768),
	string.rep('"', 100),
	"café ünï",
	"semi; DROP TABLE t",
	"'single'",
	"  spaced  ",
	"a,b%c",
}

task.spawn(function()
	local ok, e = pcall(function()
		local k = 0
		for _, name in names do
			qn.Identifier = name
			task.wait()
			task.wait()
			local want = Database.quoteName(name)
			local label = if #name > 40
				then string.sub(name, 1, 12) .. "... (" .. #name .. " bytes)"
				else name
			if #want > 32768 then
				check("quote " .. label, qn.Quoted == "" and qn.Error ~= "", qn.Error)
				note("quote " .. label .. ": error '" .. qn.Error .. "'")
			else
				check(
					"quote " .. label,
					qn.Quoted == want and qn.Error == "",
					qn.Quoted .. " / " .. qn.Error
				)
			end
			local quoted = qn.Quoted
			if name == "" then
				local err = sql("CREATE TABLE " .. quoted .. " (a INTEGER)")
				check("empty name refused", string.find(err, "can't be empty", 1, true) ~= nil, err)
			elseif quoted ~= "" and #name < 1000 then
				k += 1
				local r = rig(k, name)
				task.wait()
				local err = sql("CREATE TABLE " .. quoted .. " (id INTEGER PRIMARY KEY, v TEXT)")
				check("create " .. label, err == "", err)
				err = sql("INSERT INTO " .. quoted .. " (v) VALUES ('hello')")
				check("insert " .. label, err == "" and integer.tonumber(q.Changes) == 1, err)
				err = sql("SELECT v FROM " .. quoted)
				check("select " .. label, err == "" and q.Value == "hello", err .. " " .. q.Value)
				r.g.Key = 1i
				err = fireGate(r.g, r.gt)
				check(
					"get row " .. label,
					err == "" and r.g.Found == true and r.gm.value.v == "hello",
					err
				)
				r.sm.value = { v = "world" }
				r.s.Key = 1i
				err = fireGate(r.s, r.st)
				check("set row " .. label, err == "", err)
				err = fireGate(r.g, r.gt)
				check("get row after set " .. label, r.gm.value.v == "world", err)
				r.sm.value = { ['v" = 0 WHERE 1=1 --'] = "z" }
				err = fireGate(r.s, r.st)
				check("set row injection fails " .. label, err ~= "", err)
				err = fireGate(r.c, r.ct)
				check(
					"count rows " .. label,
					err == "" and integer.tonumber(r.c.Count) == 1,
					err .. " " .. tostring(r.c.Count)
				)
				r.d.Key = 1i
				err = fireGate(r.d, r.dt)
				check("delete row " .. label, err == "" and r.d.Found == true, err)
				err = fireGate(r.c, r.ct)
				check(
					"count after delete " .. label,
					integer.tonumber(r.c.Count) == 0,
					tostring(r.c.Count)
				)
				task.wait(0.5)
				check(
					"table gate name " .. label,
					r.tg.Ready == true and r.tg.Error == "",
					r.tg.Error
				)
			end
		end
		note(string.format("names: %d, quoted tables built: %d", #names, k))

		-- NULL vectors and colors in Column arrays
		local rv = rig(k + 1, "vc")
		task.wait()
		local err = sql("CREATE TABLE vc (id INTEGER PRIMARY KEY, p VECTOR, c COLOR)")
		check("vc created", err == "", err)
		pa.value = { Vector3(1, 2, 3) }
		check("vc insert vector", sql("INSERT INTO vc (p) VALUES (?)") == "")
		pa.value = { Color(1, 0, 0, 1) }
		check("vc insert color", sql("INSERT INTO vc (c) VALUES (?)") == "")
		pa.value = {}
		err = sql("SELECT p, c FROM vc ORDER BY id")
		local a1, a2 = c1.value, c2.value
		check(
			"vc NULL vector is zero",
			err == "" and #a1 == 2 and typeof(a1[2]) == "Vector3" and a1[2] == Vector3(0, 0, 0),
			err .. " " .. #a1
		)
		check(
			"vc NULL color is zero",
			#a2 == 2 and typeof(a2[1]) == "Color" and a2[1] == Color(0, 0, 0, 0),
			#a2
		)
		err = sql("INSERT INTO vc (p) VALUES (NULL)")
		check(
			"columns emptied after INSERT",
			err == "" and #c1.value == 0 and #c2.value == 0,
			#c1.value
		)

		-- how soon an idle Table gate sees an outside write
		local db = Database.open({ storage = rv.m })
		task.wait(8)
		local function latency()
			local before = integer.tonumber(rv.tg.RowCount)
			db:exec("INSERT INTO vc (p) VALUES (NULL)")
			local t0 = os.clock()
			for i = 1, 600 do
				task.wait()
				if integer.tonumber(rv.tg.RowCount) ~= before then
					return os.clock() - t0, i
				end
			end
			return -1, 600
		end
		local s1, t1 = latency()
		local s2, t2 = latency()
		local s3, t3 = latency()
		note(
			string.format(
				"outside write seen after: idle %.2f s (%d ticks), then %.2f s (%d), %.2f s (%d)",
				s1,
				t1,
				s2,
				t2,
				s3,
				t3
			)
		)
		check("idle table sees an outside write within 3 s", s1 >= 0 and s1 < 3, s1)
	end)
	if not ok then
		check("driver", false, e)
	end
	NQ.done = true
end)
return "started"
