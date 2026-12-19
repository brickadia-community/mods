-- Gate QA for the SQL Table and SQL Database gates and for large results: table names that
-- aren't UTF-8 in Error, a SQL Database gate with too many tables, a large table read over
-- ticks, results capped by size, and what sql keeps for gates that were deleted. Every
-- bound counts ticks or steps, not milliseconds. Sets the global TQ.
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
	for _, part in { namesPart, tooManyPart, loadingPart, resultsPart, forgetPart } do
		local ok, e = pcall(part)
		if not ok then
			check("driver", false, e)
		end
	end
	clearAll()
	TQ.done = true
end)
return "started"
