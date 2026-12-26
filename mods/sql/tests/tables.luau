-- Gate QA for the SQL Table and SQL Database gates and for large results: table names that
-- aren't UTF-8 in Error, a SQL Database gate with too many tables, a large table read over
-- ticks, results capped by size, foreign keys through the row gates, SQL Trigger gates, and
-- what sql keeps for gates that were deleted. Every bound counts ticks or steps, not
-- milliseconds, but the one on a tick with triggers that set each other off. Sets the global
-- TQ.
local Y = 12000
local function clearAll()
	for _, b in grid:InBox(Vector3i(-50, Y - 20, Z - 50), Vector3i(2100, Y + 800, Z + 50), 0) do
		b:Delete()
	end
end
clearAll()
TQ = Test.checks(math.huge)
local check, note = TQ.check, TQ.note
-- ticks until f() is true, or nil after n ticks
local function waitFor(n, f)
	for i = 1, n do
		task.wait()
		if f() then
			return i
		end
	end
	return nil
end
local function entries(t)
	local n = 0
	for _ in t do
		n += 1
	end
	return n
end
local function pending(g)
	g.Error = "\1pending"
end
local function settled(g)
	return function()
		return g.Error ~= "\1pending"
	end
end
local FFFD = "\239\191\189"

-- A table's storage whose header names the table `name`, made by renaming a real table.
local function header(name)
	local m = compOf(place("B_1x1_Gate_Variable_Map", -40, Y), "MapVar")
	m.value = {}
	local d = Database.attach(m)
	d:exec("CREATE TABLE x (a INTEGER)")
	local v = m.value
	local key = if v[0] then 0 else integer.create(0)
	v[key] = string.gsub(v[key], "^db1 x ", "db1 " .. string.gsub(name, "%%", "%%%%") .. " ")
	Database.forget(m)
	m.value = {}
	return v
end

-- A. Two tables whose names hold a byte that isn't UTF-8 (%FF in the header) and differ
-- only in case
local function namesPart()
	local hub = compOf(place("sql:database_gate", 0, Y), "sql:database")
	local first
	for i, name in { "a%FFb", "A%FFB" } do
		local tg = tableGate(hub, 20 * i, Y, nil, header(name))
		first = first or tg
	end
	waitFor(120, function()
		return integer.tonumber(hub.TableCount) == 2 and hub.Error ~= ""
	end)
	local err = tostring(hub.Error)
	check(
		"A a name clash reaches Error with U+FFFD for the bad byte",
		string.find(err, "two tables are named", 1, true) ~= nil
			and string.find(err, FFFD, 1, true) ~= nil
			and utf8.len(err) ~= nil,
		err
	)
	check("A Table Count counts both tables", integer.tonumber(hub.TableCount) == 2, hub.TableCount)
	check("A the SQL Table gate's Error is empty", tostring(first.Error) == "", first.Error)
	note("name clash: " .. string.gsub(err, FFFD, "<U+FFFD>"))
end

-- B. A SQL Database gate with 33 SQL Table gates, and a SQL Query on it
local function tooManyPart()
	local y = Y + 40
	local hub = compOf(place("sql:database_gate", 0, y), "sql:database")
	for i = 1, 33 do
		tableGate(hub, 20 * i, y)
	end
	local q = compOf(place("sql:query_simple_gate", 0, y + 30), "sql:query_simple")
	wire(hub, "database", q, "Database")
	q.SQL = "SELECT 1"
	local trig = trigger(q, 30, y + 30)
	waitFor(120, function()
		return string.find(tostring(hub.Error), "too many tables", 1, true) ~= nil
	end)
	local err = tostring(hub.Error)
	check(
		"B the SQL Database gate says it has too many tables",
		string.find(err, "too many tables: 33 SQL Table gates", 1, true) ~= nil
			and integer.tonumber(hub.TableCount) == 0,
		err .. " / " .. tostring(hub.TableCount)
	)
	pending(q)
	trig:Exec()
	local t = waitFor(10, settled(q))
	local e = tostring(q.Error)
	check(
		"B a query on it fails with too many tables",
		t ~= nil and q.Failed == true and string.find(e, "too many tables", 1, true) ~= nil,
		e
	)
	note("33 tables: " .. err)
end

-- C. A table of about 500 pages, read over ticks
local function loadingPart()
	local y = Y + 200
	local tg, mv = tableGate(nil, 0, y)
	local gr = compOf(place("sql:get_row_gate", 40, y), "sql:get_row")
	wire(tg, "Table", gr, "Table")
	local row = compOf(place("B_1x1_Gate_Variable_Map", 40, y + 10), "MapVar")
	wire(row, "mapVarRef", gr, "Row")
	gr.Key = integer.create(7)
	local trig = trigger(gr, 70, y)
	local d = Database.attach(mv)
	d:exec("CREATE TABLE big (id INTEGER PRIMARY KEY, s TEXT)")
	local text = string.rep("x", 75)
	local rows = 0
	while entries(mv.value) < 501 and rows < 49000 do
		d:exec(
			"INSERT INTO big (s) VALUES " .. table.concat(table.create(500, "(?)"), ","),
			table.create(500, text)
		)
		rows += 500
		task.wait()
	end
	local pages = entries(mv.value) - 1
	note(string.format("large table: %d rows in %d pages", rows, pages))
	-- what the build read is dropped, so the SQL Table gate reads the whole table again
	Database.forget(mv)
	-- 1. once a read starts, every tick reads further until the table is Ready
	local seen, advanced, last, ready = 0, 0, nil, nil
	for tick = 1, 900 do
		task.wait()
		local done = tonumber(string.match(tostring(tg.Error), "(%d+) of %d+ pages"))
		if done then
			seen += 1
			if last and done > last then
				advanced += 1
			end
			last = done
		elseif last and tg.Ready == true then
			ready = tick
			break
		end
	end
	note(
		string.format(
			"large table: read on %d ticks, further on %d of them, Ready at tick %s",
			seen,
			advanced,
			tostring(ready)
		)
	)
	check(
		"C the large table becomes Ready",
		ready ~= nil and integer.tonumber(tg.RowCount) == rows,
		tostring(tg.RowCount) .. " " .. tostring(tg.Error)
	)
	check("C it is read over more than one tick", seen >= 2, seen)
	-- a read every tick, not once per poll round (12 ticks): a tick in which another poll took
	-- the time may be missed
	check(
		"C it is read further on nearly every tick",
		advanced >= math.floor(seen * 0.75),
		string.format("%d of %d", advanced, seen)
	)
	-- a SQL Database gate doesn't call the table missing while it is being read again
	local hub = compOf(place("sql:database_gate", -40, y), "sql:database")
	wire(hub, "database", tg, "Database")
	local _, kids = tableGate(hub, -20, y)
	Database.attach(kids)
		:exec("CREATE TABLE kids (id INTEGER PRIMARY KEY, big INTEGER REFERENCES big)")
	local both = waitFor(240, function()
		return integer.tonumber(hub.TableCount) == 2
	end)
	check("C the SQL Database gate has both tables", both ~= nil, hub.TableCount)
	Database.forget(mv)
	local reading, said = 0, ""
	waitFor(900, function()
		said = if said == "" then tostring(hub.Error) else said
		if string.find(tostring(tg.Error), "of %d+ pages") then
			reading += 1
		end
		return reading > 0 and tg.Ready == true
	end)
	check("C its Error stays empty while one is read", reading >= 2 and said == "", said)
	for _, x in { -40, -20 } do
		at(x, y):Delete()
	end
	-- 2. a rewrite of the whole Map Var; SQL Get Row at once fails with how far the read is
	local all = mv.value
	local key = if all[0] then 0 else integer.create(0)
	all[key] ..= "\nx"
	mv.value = all
	pending(gr)
	trig:Exec()
	local t = waitFor(10, settled(gr))
	local e = tostring(gr.Error)
	check(
		"C SQL Get Row on a table being read fails with the pages read",
		t ~= nil
			and gr.Failed == true
			and string.find(e, "still being read (", 1, true) ~= nil
			and string.find(e, "pages so far", 1, true) ~= nil,
		e
	)
	note("loading: " .. e)
	-- the SQL Table gate's next poll sees the rewrite
	waitFor(60, function()
		return tg.Ready ~= true
	end)
	t = waitFor(900, function()
		return tg.Ready == true
	end)
	check("C the rewritten table becomes Ready", t ~= nil, tg.Error)
	pending(gr)
	trig:Exec()
	t = waitFor(10, settled(gr))
	check(
		"C SQL Get Row once Ready",
		t ~= nil and gr.Failed == false and gr.Found == true and row.value.s == text,
		gr.Error
	)
	-- 3. two tables being read: the one that waited longest is read first
	local value = mv.value
	local a = compOf(place("sql:table_gate", 120, y), "sql:table")
	local b = compOf(place("sql:table_gate", 140, y), "sql:table")
	local ma = compOf(place("B_1x1_Gate_Variable_Map", 120, y + 10), "MapVar")
	local mb = compOf(place("B_1x1_Gate_Variable_Map", 140, y + 10), "MapVar")
	ma.value, mb.value = value, value
	wire(ma, "mapVarRef", a, "Storage")
	local reading = function(g)
		return string.find(tostring(g.Error), "pages so far", 1, true) ~= nil
	end
	waitFor(120, function()
		return reading(a)
	end)
	wire(mb, "mapVarRef", b, "Storage")
	waitFor(120, function()
		return reading(b) or b.Ready == true
	end)
	local readyA, readyB
	for tick = 1, 1800 do
		task.wait()
		readyA = readyA or (a.Ready == true and tick) or nil
		readyB = readyB or (b.Ready == true and tick) or nil
		if readyA and readyB then
			break
		end
	end
	note(
		string.format(
			"two tables: the first Ready after %s ticks, the second after %s",
			tostring(readyA),
			tostring(readyB)
		)
	)
	check(
		"C two tables being read are both Ready, the older first",
		readyA ~= nil and readyB ~= nil and readyA < readyB,
		tostring(readyA) .. " " .. tostring(readyB)
	)
end

-- D. Results capped by size: SQL Query (Advanced) with four Column Array Vars and a Row
-- Map Var. Each run ends within three ticks of its pulse.
local function resultsPart()
	local y = Y + 400
	local hub = compOf(place("sql:database_gate", 0, y), "sql:database")
	local tg = tableGate(hub, 20, y)
	tg.TableName = "t"
	local q = compOf(place("sql:query_gate", 140, y), "sql:query")
	wire(hub, "database", q, "Database")
	local pa = compOf(place("B_1x1_Gate_Variable_Array", 160, y), "Array")
	wire(pa, "arrayVarRef", q, "Parameters")
	local cols = {}
	for i = 1, 4 do
		cols[i] = compOf(place("B_1x1_Gate_Variable_Array", 180 + 20 * i, y), "Array")
		wire(cols[i], "arrayVarRef", q, "Column" .. i)
	end
	local rowm = compOf(place("B_1x1_Gate_Variable_Map", 300, y + 10), "MapVar")
	wire(rowm, "mapVarRef", q, "Row")
	local trig = trigger(q, 330, y)
	local db = Database.attach(hub)
	task.wait()
	db:exec("CREATE TABLE t (x INTEGER)")
	local vals = table.create(5000)
	for i = 1, 5000 do
		vals[i] = "(" .. i .. ")"
	end
	db:exec("INSERT INTO t (x) VALUES " .. table.concat(vals, ","))
	local CASES = {
		-- 128,000 bytes a row: past 1 MiB of text by the ninth row
		{
			"a long parameter in every row",
			"SELECT ?1,?1,?1,?1 FROM t",
			string.rep("a", 32000),
			0,
			"its result holds more than 1048576 bytes of text",
		},
		-- 5,000 rows of 4 cells of 52 bytes: just under 1 MiB
		{ "many rows just under the cap", "SELECT ?1,?1,?1,?1 FROM t", string.rep("a", 52), 5000 },
		-- 8 rows of 4 cells of 32,000 bytes: just under 1 MiB
		{
			"few rows just under the cap",
			"SELECT ?1,?1,?1,?1 FROM t WHERE x <= 8",
			string.rep("a", 32000),
			8,
		},
		-- 4,000 different texts to check
		{
			"distinct texts",
			"SELECT x||?1,x||?1,x||?1,x||?1 FROM t WHERE x <= 1000",
			string.rep("a", 18),
			1000,
		},
	}
	for _, case in CASES do
		local name, sqlText, param, cells, err = case[1], case[2], case[3], case[4], case[5]
		waitFor(20, function()
			return false
		end)
		q.SQL = sqlText
		pa.value = { param }
		pending(q)
		trig:Exec()
		local t = waitFor(30, settled(q))
		local e = tostring(q.Error)
		local got = #cols[1].value
		note(
			string.format(
				"result, %s: %s ticks, %d cells, Error: %s",
				name,
				tostring(t),
				got,
				string.sub(e, 1, 90)
			)
		)
		check("D " .. name .. " ends within three ticks", t ~= nil and t <= 3, t)
		if err then
			check(
				"D " .. name .. " fails at the cap",
				q.Failed == true and string.find(e, err, 1, true) ~= nil and got == 0,
				e
			)
		else
			check(
				"D " .. name .. " works",
				q.Failed == false and e == "" and got == cells and #cols[4].value == cells,
				e .. " " .. got
			)
		end
	end
end

-- F. Foreign keys through SQL Set Row and SQL Delete Row, which find the other tables in the
-- SQL Database gates their table is wired to, and what a SQL Database gate says of a table
-- that isn't wired
local function keysPart()
	local y = Y + 500
	local hub = compOf(place("sql:database_gate", 0, y), "sql:database")
	local teams, teamsMap = tableGate(hub, 20, y, "teams")
	local members, membersMap = tableGate(hub, 40, y, "members")
	local db = Database.attach(hub)
	task.wait()
	db:exec("CREATE TABLE teams (id INTEGER PRIMARY KEY, points INTEGER)")
	db:exec(
		"CREATE TABLE members (id INTEGER PRIMARY KEY, team INTEGER REFERENCES teams, n INTEGER)"
	)
	db:exec("INSERT INTO teams VALUES (1, 10), (2, 20)")
	local function gate(id, x)
		local g = compOf(place("sql:" .. id .. "_gate", x, y + 30), "sql:" .. id)
		return g, trigger(g, x + 30, y + 30)
	end
	local set, setTrig = gate("set_row", 0)
	local row = compOf(place("B_1x1_Gate_Variable_Map", 80, y + 10), "MapVar")
	wire(row, "mapVarRef", set, "Row")
	wire(members, "Table", set, "Table")
	local del, delTrig = gate("delete_row", 100)
	wire(teams, "Table", del, "Table")
	local function setRow(key, values)
		set.Key = integer.create(key)
		row.value = values
		return tostring(fireGate(set, setTrig))
	end
	local function deleteRow(key)
		del.Key = integer.create(key)
		return tostring(fireGate(del, delTrig))
	end
	local function has(name, got, text)
		check("F " .. name, string.find(got, text, 1, true) ~= nil, got)
	end
	local one, two, nine = integer.create(1), integer.create(2), integer.create(9)
	local e = setRow(0, { team = one, n = one })
	check("F SQL Set Row with a key that is there", e == "" and set.Failed == false, e)
	e = setRow(0, { team = nine })
	has(
		"SQL Set Row with a key that isn't fails",
		e,
		"FOREIGN KEY constraint failed\nmembers (team)"
	)
	check("F and sets Failed", set.Failed == true, set.Failed)
	has("SQL Set Row on a row that is there", setRow(1, { team = nine }), "FOREIGN KEY")
	has(
		"SQL Delete Row of a row in use fails",
		deleteRow(1),
		"members (team) still points at teams (id)"
	)
	check("F and sets Failed", del.Failed == true, del.Failed)
	-- in one tick, so that the SQL Table gates don't read the table first
	for name, single in
		{
			["a SQL Table gate"] = Database.attach(teams),
			["a Map Var"] = Database.attach(teamsMap),
			["Sql.open"] = Database.open({ storage = teamsMap, name = "teams" }),
		}
	do
		Database.forget(membersMap)
		local ok, err = pcall(single.exec, single, "DELETE FROM teams WHERE id = 1")
		local why = if type(err) == "table" then err.dbError else err
		check("F " .. name .. " finds rows of a table not read yet", not ok, why)
		has("and names them", tostring(why), "members (team) still points at teams (id)")
	end
	e = deleteRow(2)
	check("F SQL Delete Row of a free row", e == "" and del.Found == true, e)
	db:exec("INSERT INTO teams VALUES (2, 20)")
	waitFor(120, function()
		return integer.tonumber(hub.TableCount) == 2
	end)
	check("F the SQL Database gate's Error is empty", tostring(hub.Error) == "", hub.Error)

	-- two tables further on, whose rows go with a team's
	do
		local fans = tableGate(hub, 200, y, "fans")
		local notes = tableGate(hub, 220, y, "notes")
		task.wait()
		db:exec(
			"CREATE TABLE fans (id INTEGER PRIMARY KEY, team INTEGER REFERENCES teams "
				.. "ON DELETE CASCADE ON UPDATE CASCADE)"
		)
		db:exec(
			"CREATE TABLE notes (id INTEGER PRIMARY KEY, fan INTEGER REFERENCES fans "
				.. "ON DELETE SET NULL)"
		)
		db:exec("INSERT INTO teams VALUES (3, 30), (4, 40)")
		db:exec("INSERT INTO fans VALUES (1, 3), (2, 3), (3, 4)")
		db:exec("INSERT INTO notes VALUES (1, 1), (2, 3)")
		local function left()
			local r = db:exec(
				"SELECT (SELECT group_concat(id) FROM fans) AS f, "
					.. "(SELECT count(*) FROM notes WHERE fan IS NULL) AS n"
			)
			return tostring(r.rows[1].f) .. " " .. tostring(r.rows[1].n)
		end
		e = deleteRow(3)
		check("F SQL Delete Row with ON DELETE CASCADE", e == "" and del.Found == true, e)
		check("F deletes the rows that pointed at it", left() == "3 1", left())
		local t = waitFor(240, function()
			return integer.tonumber(fans.RowCount) == 1
		end)
		check("F and their SQL Table gate counts the rest", t ~= nil, fans.RowCount)
		db:exec("INSERT INTO members (id, team) VALUES (50, 4)")
		has("SQL Delete Row that another key stops", deleteRow(4), "members (team) still points")
		check("F deletes nothing", left() == "3 1", left())
		db:exec("DELETE FROM members WHERE id = 50")
		db:exec("DELETE FROM teams WHERE id = 4")
		check("F and then does", left() == "nil 2", left())
		db:exec("DROP TABLE notes")
		db:exec("DROP TABLE fans")
		for _, x in { 200, 220 } do
			at(x, y):Delete()
		end
	end

	-- the same members on a second SQL Database gate, with other teams
	local hub2 = compOf(place("sql:database_gate", 0, y + 60), "sql:database")
	local members2 = compOf(place("sql:table_gate", 20, y + 60), "sql:table")
	wire(hub2, "database", members2, "Database")
	wire(membersMap, "mapVarRef", members2, "Storage")
	local t = waitFor(240, function()
		return tostring(hub2.Error) ~= ""
	end)
	local text = "members references teams, but no wired table has that name"
	check(
		"F the SQL Database gate names the missing table",
		t ~= nil and hub2.Error == text,
		hub2.Error
	)
	note("missing table: " .. tostring(hub2.Error))
	e = setRow(0, { team = two })
	check("F the table of the other SQL Database gate is found", e == "", e)
	tableGate(hub2, 40, y + 60, "teams", teamsMap.value)
	t = waitFor(240, function()
		return tostring(hub2.Error) == ""
	end)
	check("F which goes once it is wired", t ~= nil, hub2.Error)
	has(
		"two tables named teams",
		setRow(0, { team = two }),
		"can't tell which table members (team)"
	)
	for _, x in { 0, 20, 40 } do
		at(x, y + 60):Delete()
	end
	-- the game tells of a detached gate a few ticks after the delete
	waitFor(20, function()
		return false
	end)

	-- the parent's SQL Table gate goes
	at(20, y):Delete()
	t = waitFor(240, function()
		return tostring(hub.Error) == text
	end)
	check("F the SQL Database gate says so when it goes", t ~= nil, hub.Error)
	has("SQL Set Row without the table fails", setRow(0, { team = one }), "no such table: teams\n")
	has("and says to wire it", setRow(0, { team = one }), "wire its SQL Table gate")
	e = setRow(0, { n = one })
	check("F a row without a key works", e == "" and set.Failed == false, e)
end

-- G. SQL Trigger gates: what they fire and say while their table comes, goes, and gets another
-- name, how they are rewired and deleted, and triggers that set each other off
local function triggersPart()
	local y = Y + 700
	local T = Database._triggers()
	local base = Database.cached().triggerGates
	local hub = compOf(place("sql:database_gate", 0, y), "sql:database")
	local items, itemsMap = tableGate(hub, 20, y, "items")
	tableGate(hub, 40, y, "log")
	local db = Database.attach(hub)

	-- A SQL Trigger gate on hub at (x, y + 30) that keeps what it fires in an Array Var
	local function triggerGate(x, name, statement)
		local g = compOf(place("sql:trigger_gate", x, y + 30), "sql:trigger")
		g.Table = name
		g.Statement = statement or ""
		wire(hub, "database", g, "Database")
		local cat = compOf(place("B_1x1_Gate_Variable_Array", x, y + 40), "Array")
		cat.value = {}
		local push = compOf(place("B_1x1_Gate_Exec_ArrayVar_Push", x, y + 50), "ArrayVarPush")
		wire(g, "ExecOut", push, "exec")
		wire(g, "Rows", push, "value")
		wire(cat, "arrayVarRef", push, "arrayVarRef")
		return g, cat
	end
	-- The Rows of every time it fired since the last look, once a few ticks have passed.
	local function fired(cat, ticks)
		waitFor(ticks or 8, function()
			return false
		end)
		local out = {}
		for i, v in cat.value do
			out[i] = tostring(num(v))
		end
		cat.value = {}
		return table.concat(out, " ")
	end
	local function shows(label, g, text, ticks)
		local t = waitFor(ticks or 150, function()
			return g.Error == text
		end)
		check("G " .. label, t ~= nil, g.Error)
	end
	local function logged()
		local out = {}
		for _, row in db:exec("SELECT e, was, now FROM log ORDER BY rowid").values do
			table.insert(
				out,
				`{row[1]} {if row[2] == Database.NULL then "-" else row[2]} {if row[3]
						== Database.NULL
					then "-"
					else row[3]}`
			)
		end
		db:exec("DELETE FROM log")
		return table.concat(out, "; ")
	end

	-- named before the table is there
	local g, cat =
		triggerGate(0, "items", "INSERT INTO log VALUES (:event, :old_price, :new_price)")
	shows("a table that isn't there yet shows in Error", g, "no such table: items")
	db:exec("CREATE TABLE log (e TEXT, was INTEGER, now INTEGER)")
	db:exec("CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT, price INTEGER)")
	db:exec("INSERT INTO items VALUES (1, 'ax', 5), (2, 'bow', 7)")
	check("G and it works from the first row on", fired(cat) == "2", cat.value)
	check("G Error is empty again", g.Error == "" and g.Failed == false, g.Error)
	check(
		"G Event, Rows, and Row ID",
		g.Event == "insert" and num(g.Rows) == 2 and num(g.RowId) == 1,
		g.Event
	)
	check("G Statement ran for each row", logged() == "insert - 5; insert - 7")

	-- the row gates
	local rowVar = compOf(place("B_1x1_Gate_Variable_Map", 200, y + 10), "MapVar")
	local set = compOf(place("sql:set_row_gate", 200, y), "sql:set_row")
	wire(items, "Table", set, "Table")
	wire(rowVar, "mapVarRef", set, "Row")
	rowVar.value = { price = integer.create(9) }
	set.Key = integer.create(2)
	local e = fireGate(set, trigger(set, 220, y))
	check("G SQL Set Row fires it", e == "" and fired(cat) == "1" and g.Event == "update", e)
	check("G with old and new values", logged() == "update 7 9")
	local delete = compOf(place("sql:delete_row_gate", 240, y), "sql:delete_row")
	wire(items, "Table", delete, "Table")
	delete.Key = integer.create(2)
	e = fireGate(delete, trigger(delete, 260, y))
	check("G SQL Delete Row fires it", e == "" and fired(cat) == "1" and g.Event == "delete", e)
	check("G with old values only", logged() == "delete 9 -")

	-- the same storage on another SQL Database gate
	local hub2 = compOf(place("sql:database_gate", 300, y), "sql:database")
	local items2 = compOf(place("sql:table_gate", 320, y), "sql:table")
	items2.TableName = "items"
	wire(hub2, "database", items2, "Database")
	wire(itemsMap, "mapVarRef", items2, "Storage")
	waitFor(240, function()
		return items2.Ready == true
	end)
	Database.attach(hub2):exec("UPDATE items SET price = 6")
	check("G a change through another SQL Database gate fires it", fired(cat) == "1", g.Error)
	check("G and runs Statement on its own", logged() == "update 5 6")

	-- the settings, and several gates on one table
	local all, allCat = triggerGate(20, "ITEMS")
	local some, someCat = triggerGate(40, "items")
	some.OnInsert = false
	some.OnDelete = false
	some.Columns = 'name, "price"'
	waitFor(5, function()
		return false
	end)
	db:exec("INSERT INTO items VALUES (3, 'cup', 1)")
	db:exec("UPDATE items SET id = id + 10")
	db:exec("UPDATE items SET price = 2 WHERE id = 13")
	db:exec("DELETE FROM items WHERE id = 13")
	local a, b, c = fired(cat), fired(allCat), fired(someCat)
	check("G each gate fires for what it is set to", a == "1 2 1 1" and b == a and c == "1", c)
	check("G Row ID after an id changed", num(some.RowId) == 13, some.RowId)
	db:exec("DELETE FROM log")
	some.Columns = "name, cost"
	shows("a column that isn't there shows in Error", some, "table items has no column named cost")
	some.Columns = ""
	shows("and goes with it", some, "")

	-- a Statement that fails: Exec Out still fires, and nothing of it counts
	db:exec("INSERT INTO items VALUES (4, 'dye', 3), (5, 'egg', NULL)")
	fired(cat)
	db:exec("DELETE FROM log")
	some.Statement = "INSERT INTO log (e, now) SELECT :event, :new_price "
		.. "WHERE :new_price > 0 OR abs(-9223372036854775807 - 1)"
	db:exec("UPDATE items SET price = price WHERE id IN (4, 5)")
	fired(cat)
	check(
		"G a Statement that fails",
		some.Failed == true
			and string.find(some.Error, "at row 2 of 2; Statement changed nothing", 1, true)
				~= nil,
		some.Error
	)
	local fires = fired(someCat)
	check("G fires Exec Out too", fires == "2", fires)
	check("G and leaves nothing behind", logged() == "update 3 3; update - -")
	some.Statement = "INSERT INTO log (e) VALUES (:new_cost)"
	local wrong = waitFor(150, function()
		return some.Error == "no such column: cost (in :new_cost)"
	end)
	check("G a wrong name in Statement shows in Error, alone", wrong ~= nil, some.Error)
	some.Statement = ""
	shows("and goes with it", some, "")
	check("G as does its position", num(some.ErrorPosition) == -1, some.ErrorPosition)

	-- changes that still wait when Table is cleared
	db:exec("INSERT INTO items VALUES (100, 'wait', 1)")
	fired(allCat)
	all.Table = "items"
	shows("before Table is cleared", all, "")
	for i = 1, 60 do
		db:exec("INSERT INTO items VALUES (?, 'wait', 1)", { integer.create(100 + i) })
	end
	all.Table = ""
	shows("once it is", all, "Table is empty:\nwrite the name of the table to watch in it")
	fired(allCat)
	check("G clearing Table drops what waits", fired(allCat, 20) == "", allCat.value)
	all.Table = "items"
	shows("and writing it again", all, "")
	db:exec("DELETE FROM items WHERE id = 160")
	check("G starts anew", fired(allCat) == "1", all.Error)

	-- turned off while changes wait
	for i = 1, 60 do
		db:exec("UPDATE items SET price = ? WHERE id = 101", { integer.create(i) })
	end
	all.OnInsert, all.OnUpdate, all.OnDelete = false, false, false
	shows("turned off", all, "")
	fired(allCat)
	check("G turned off, it drops what waits", fired(allCat, 20) == "", allCat.value)
	all.OnInsert, all.OnUpdate, all.OnDelete = true, true, true
	shows("and on again", all, "")

	-- what is wrong with Statement shows before any change, with its place
	all.Statement = "SELECT 1; SELECT 2"
	local both = "a logic gate runs one statement at a time:\n"
		.. "run several in one call from Lua, with sql's db:exec"
	shows("two statements", all, both)
	check("G with the place of the second", num(all.ErrorPosition) == 9, all.ErrorPosition)
	all.Statement = ""
	shows("and then none", all, "")
	check("G and no place", num(all.ErrorPosition) == -1, all.ErrorPosition)
	db:exec("DELETE FROM items WHERE id >= 100")
	-- the others go through all of it, one statement a tick
	fired(cat, 180)
	fired(allCat)
	fired(someCat)
	logged()

	-- another name, dropped, and made again
	db:exec("ALTER TABLE items RENAME TO things")
	shows("a renamed table shows in Error", g, "no such table: items")
	db:exec("INSERT INTO things VALUES (20, 'fan', 1)")
	check("G and its changes don't fire", fired(cat) == "", g.Error)
	all.Table = "things"
	shows("the new name in Table finds it", all, "")
	db:exec("INSERT INTO things VALUES (21, 'gem', 1)")
	check("G and fires", fired(allCat) ~= "", all.Error)
	db:exec("ALTER TABLE things RENAME TO items")
	db:exec("UPDATE items SET price = 0 WHERE id = 21")
	check("G the old name is found again", fired(cat) == "1", g.Error)
	db:exec("DROP TABLE items")
	shows("a dropped table shows in Error", g, "no such table: items")
	check("G dropping it fires nothing", fired(cat) == "", g.Error)
	db:exec("CREATE TABLE items (id INTEGER PRIMARY KEY, price INTEGER)")
	db:exec("INSERT INTO items VALUES (1, 1)")
	check("G and made again, it fires", fired(cat) == "1", g.Error)

	-- a wire to another SQL Database gate, and none. The game keeps the last value of an input
	-- whose wire is removed, so only a new wire or a deleted SQL Database gate shows.
	local hub3 = compOf(place("sql:database_gate", 400, y), "sql:database")
	tableGate(hub3, 420, y, "items")
	local db3 = Database.attach(hub3)
	waitFor(5, function()
		return false
	end)
	db3:exec("CREATE TABLE items (id INTEGER PRIMARY KEY)")
	all.Table = "items"
	hub:Disconnect(
		Test.port(hub.type.outputs, "Database"),
		all,
		Test.port(all.type.inputs, "Database")
	)
	wire(hub3, "database", all, "Database")
	shows("rewired to another SQL Database gate", all, "")
	waitFor(20, function()
		return false
	end)
	fired(allCat)
	db:exec("INSERT INTO items VALUES (2, 1)")
	check("G it no longer hears the old one", fired(allCat) == "", all.Error)
	db3:exec("INSERT INTO items VALUES (1), (2), (3)")
	check("G and hears the new one", fired(allCat) == "3", all.Error)
	at(400, y):Delete()
	shows(
		"once the SQL Database gate is deleted",
		all,
		"Database isn't wired to a SQL Database gate",
		300
	)

	-- a change that Statement can't go through in time
	db:exec("DELETE FROM items")
	fired(cat)
	logged()
	db:exec(
		"WITH RECURSIVE n (i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 5000) "
			.. "INSERT INTO items SELECT i, i FROM n"
	)
	local once = fired(cat, 20)
	check("G a change of 5,000 rows fires once", once == "5000", once)
	check(
		"G and a Statement without the time for all of them changes nothing",
		g.Failed == true
			and string.find(g.Error, "ran longer than", 1, true) ~= nil
			and string.find(g.Error, "of 5000; Statement changed nothing", 1, true) ~= nil
			and logged() == "",
		g.Error
	)
	note("5,000 rows: " .. string.gsub(g.Error, "\n", " / "))
	db:exec("DELETE FROM items")

	-- two gates on one table that both write to it: each change makes two more
	local most = T.limits.MAX_ITEMS
	T.limits.MAX_ITEMS = 40
	for _, x in { g, some } do
		x.OnUpdate, x.OnDelete, x.OnInsert = false, false, true
		x.Statement = "INSERT INTO items (price) VALUES (:new_price)"
	end
	waitFor(10, function()
		return false
	end)
	db:exec("INSERT INTO items VALUES (1, 1)")
	local slowest, lostAt = 0, nil
	for i = 1, 240 do
		local t0 = os.clock()
		task.wait()
		slowest = math.max(slowest, os.clock() - t0)
		if not lostAt and string.find(g.Error, "were dropped", 1, true) then
			lostAt = i
		end
	end
	local n = num(db:exec("SELECT count(*) FROM items").values[1][1])
	check("G gates that set each other off drop the newest and say so", lostAt ~= nil, g.Error)
	check("G and write a few rows a tick, not more and more", n > 100 and n < 2000, n)
	check("G and no tick takes long", slowest < 0.25, slowest)
	note(string.format("%d rows in 240 ticks, the longest %.0f ms; %s", n, slowest * 1000, g.Error))
	g.Statement, some.Statement = "", ""
	fired(cat, 100)
	n = num(db:exec("SELECT count(*) FROM items").values[1][1])
	check("G they stop once Statement is empty", fired(cat, 20) == "", cat.value)
	T.limits.MAX_ITEMS = most
	db:exec("INSERT INTO items (price) VALUES (1)")
	check(
		"G and the next change clears Error",
		fired(cat) == "1"
			and g.Error == ""
			and num(db:exec("SELECT count(*) FROM items").values[1][1]) == n + 1,
		g.Error
	)

	-- deleted gates listen no more
	local boxes = {}
	for _, st in db.list do
		table.insert(boxes, st.box)
	end
	local listen = #boxes[1].list + #boxes[2].list
	check("G two gates listen before they are deleted", listen == 2, listen)
	for _, x in { 0, 20, 40 } do
		at(x, y + 30):Delete()
	end
	local gone = waitFor(60, function()
		return Database.cached().triggerGates == base
	end)
	check(
		"G and none after",
		gone ~= nil and #boxes[1].list + #boxes[2].list == 0 and not boxes[1].insert,
		Database.cached().triggerGates
	)
end

-- E. What sql keeps for 200 SQL Table gates with filled Map Vars and their SQL Database
-- gate goes once they are deleted
local function forgetPart()
	local y = Y + 600
	local m0 = compOf(place("B_1x1_Gate_Variable_Map", -40, y), "MapVar")
	m0.value = {}
	local d0 = Database.attach(m0)
	d0:exec("CREATE TABLE big (id INTEGER PRIMARY KEY, s TEXT, n INTEGER)")
	local vals = {}
	for i = 1, 1000 do
		vals[i] = "('ExamplePlayer row " .. i .. "', " .. i .. ")"
	end
	d0:exec("INSERT INTO big (s, n) VALUES " .. table.concat(vals, ","))
	local template = m0.value
	Database.forget(m0)
	m0.value = {}
	task.wait()
	local KINDS =
		{ "databases", "storages", "states", "tableGates", "databaseGates", "orphans", "loading" }
	local function show(c)
		local t = {}
		for _, k in KINDS do
			table.insert(t, k .. " " .. tostring(c[k]))
		end
		return table.concat(t, ", ")
	end
	local base = Database.cached()
	note("cached before: " .. show(base))
	for cycle = 1, 2 do
		local hub = compOf(place("sql:database_gate", 0, y + 50), "sql:database")
		local list = {}
		for i = 1, 200 do
			list[i] = tableGate(if i <= 32 then hub else nil, i * 10, y, nil, template)
		end
		local t = waitFor(600, function()
			for _, tg in list do
				if tg.Ready ~= true then
					return false
				end
			end
			return true
		end)
		local full = Database.cached()
		check("E cycle " .. cycle .. ": 200 tables Ready", t ~= nil, t)
		check(
			"E cycle " .. cycle .. ": sql keeps an entry for each gate and Map Var",
			full.tableGates >= base.tableGates + 200
				and full.databaseGates >= base.databaseGates + 1
				and full.storages >= base.storages + 200
				and full.states >= base.states + 200,
			show(full)
		)
		for _, b in grid:InBox(Vector3i(-50, y - 20, Z - 50), Vector3i(2100, y + 80, Z + 50), 0) do
			b:Delete()
		end
		local after, back
		local gone = waitFor(300, function()
			after, back = Database.cached(), true
			for _, k in KINDS do
				if (after[k] or 0) > (base[k] or 0) then
					back = false
				end
			end
			return back
		end)
		-- the game tells of a detached gate a few ticks after the delete
		check(
			"E cycle " .. cycle .. ": every entry goes within 60 ticks of the delete",
			gone ~= nil and gone <= 60,
			tostring(gone) .. " ticks: " .. show(after)
		)
		if cycle == 2 then
			note("cached with 200 tables: " .. show(full))
			note(string.format("cached %d ticks after deleting them: %s", gone or -1, show(after)))
		end
	end
end

task.spawn(function()
	for _, part in
		{ namesPart, tooManyPart, loadingPart, resultsPart, keysPart, triggersPart, forgetPart }
	do
		local ok, e = pcall(part)
		if not ok then
			check("driver", false, e)
		end
	end
	clearAll()
	TQ.done = true
end)
return "started"
