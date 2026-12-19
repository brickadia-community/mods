-- Gate QA for what a run writes and when: a result text that no text field can hold fails
-- the run before its first write, the database time per tick makes a burst of gates wait
-- instead of fail, and a gate pulsed every tick doesn't keep another from running. Sets the
-- global OQ.
local Y = 9000
for _, b in grid:InBox(Vector3i(-50, Y - 20, Z - 50), Vector3i(900, Y + 200, Z + 50), 0) do
	b:Delete()
end
OQ = Test.checks(math.huge)
local check, note = OQ.check, OQ.note

local hub = compOf(place("sql:database_gate", 0, Y), "sql:database")
tableGate(hub, 20, Y, "t")
tableGate(hub, 40, Y, "big")

local simple = compOf(place("sql:query_simple_gate", 100, Y), "sql:query_simple")
local one = compOf(place("sql:query_one_gate", 140, Y), "sql:query_one")
local adv = compOf(place("sql:query_gate", 180, Y), "sql:query")
local col1 = compOf(place("B_1x1_Gate_Variable_Array", 200, Y + 20), "Array")
local rowm = compOf(place("B_1x1_Gate_Variable_Map", 220, Y + 20), "MapVar")
wire(col1, "arrayVarRef", adv, "Column1")
wire(rowm, "mapVarRef", adv, "Row")
local GATES = { simple = simple, one = one, adv = adv }
local TRIG = {}
for name, g in GATES do
	wire(hub, "database", g, "Database")
end
TRIG.simple = trigger(simple, 120, Y)
TRIG.one = trigger(one, 160, Y)
TRIG.adv = trigger(adv, 240, Y)

-- a burst of SQL Query gates, each with its own trigger
local burst = {}
for k = 1, 12 do
	local g = compOf(place("sql:query_simple_gate", 300 + 40 * k, Y), "sql:query_simple")
	wire(hub, "database", g, "Database")
	burst[k] = { g = g, t = trigger(g, 300 + 40 * k, Y + 40) }
end

local function fire(name, sqlText)
	GATES[name].SQL = sqlText
	return fireGate(GATES[name], TRIG[name])
end

task.spawn(function()
	local ok, e = pcall(function()
		local db = Database.attach(hub)
		task.wait()
		task.wait()
		assert(db:try("CREATE TABLE t (s TEXT)"))
		assert(db:try("INSERT INTO t VALUES ('a'), ('b'), ('c')"))

		-- 1. A NUL in a result fails the run before it writes anything
		local NUL_SQL = [[SELECT json_extract('"\u0000"', '$'), 'y']]
		fire("simple", "SELECT s, 'x' FROM t")
		local err = fire("simple", NUL_SQL)
		check(
			"1 SQL Query with a NUL fails",
			simple.Failed == true and string.find(err, "Value can't hold", 1, true) ~= nil,
			err
		)
		check(
			"1 SQL Query keeps Row Count and Value",
			integer.tonumber(simple.RowCount) == 3 and simple.Value == "a",
			tostring(simple.RowCount) .. " " .. simple.Value
		)
		fire("one", "SELECT s, 'x' FROM t")
		err = fire("one", NUL_SQL)
		check(
			"1 SQL Query One with a NUL fails",
			one.Failed == true and string.find(err, "Value 1 can't hold", 1, true) ~= nil,
			err
		)
		check(
			"1 SQL Query One keeps its values",
			one.Found == true and one.Value1 == "a" and one.Value2 == "x",
			one.Value1 .. " " .. one.Value2
		)
		fire("adv", "SELECT s, 'x' FROM t")
		check(
			"1 SQL Query (Advanced) wrote its variables",
			#col1.value == 3 and rowm.value.s == "a"
		)
		err = fire("adv", NUL_SQL)
		task.wait()
		check(
			"1 SQL Query (Advanced) with a NUL fails",
			adv.Failed == true and string.find(err, "can't hold", 1, true) ~= nil,
			err
		)
		check(
			"1 SQL Query (Advanced) keeps Row Count and Value",
			integer.tonumber(adv.RowCount) == 3 and adv.Value == "a",
			tostring(adv.RowCount) .. " " .. adv.Value
		)
		check(
			"1 SQL Query (Advanced) empties the variables it writes",
			#col1.value == 0 and next(rowm.value) == nil,
			#col1.value
		)
		err = fire("adv", [[SELECT 'z', json_extract('"a\u0000b"', '$')]])
		task.wait()
		check(
			"1 a NUL in a column fails the same way",
			adv.Failed == true
				and string.find(err, "can't hold", 1, true) ~= nil
				and adv.Value == "a",
			err
		)
		note("NUL in a result: " .. err)

		-- 2. A burst of 12 gates whose statements take about 1.5 ms each, all pulsed in one
		-- tick: they wait for database time and all work
		assert(db:try("CREATE TABLE big (s TEXT)"))
		local rows = 200
		local function fill(n)
			assert(db:try("DELETE FROM big"))
			local text = string.rep("x", 1000)
			for _ = 1, n // 100 do
				local list = table.create(100, "(?)")
				local params = table.create(100, text)
				assert(db:try("INSERT INTO big (s) VALUES " .. table.concat(list, ", "), params))
			end
		end
		local SLOW = "SELECT count(*) FROM big WHERE length(s) > ? + 5000"
		local ms = 0
		for _ = 1, 4 do
			fill(rows)
			local t0 = os.clock()
			for _ = 1, 5 do
				assert(db:try(SLOW, { "1" }))
			end
			ms = (os.clock() - t0) * 200
			if ms >= 1.2 and ms <= 2 then
				break
			end
			rows = math.clamp(
				math.floor(rows * 1.5 / math.max(ms, 0.01) / 100 + 0.5) * 100,
				100,
				20000
			)
			task.wait()
		end
		note(string.format("burst statement: %d rows, %.2f ms", rows, ms))
		for k, b in burst do
			b.g.SQL = SLOW
			b.g.Param1 = tostring(k)
			b.g.Error = "\1pending"
		end
		task.wait()
		for _, b in burst do
			b.t:Exec()
		end
		local doneAt, waited = {}, 0
		for tick = 1, 120 do
			task.wait()
			waited = tick
			local all = true
			for k, b in burst do
				if not doneAt[k] then
					if b.g.Error ~= "\1pending" then
						doneAt[k] = tick
					else
						all = false
					end
				end
			end
			if all then
				break
			end
		end
		local failed, ticks, last = 0, {}, 0
		for k, b in burst do
			if b.g.Failed or b.g.Error ~= "" then
				failed += 1
				note(string.format("burst gate %d: %s", k, b.g.Error))
			end
			if doneAt[k] then
				ticks[doneAt[k]] = true
				last = math.max(last, doneAt[k])
			end
		end
		local spread = 0
		for _ in ticks do
			spread += 1
		end
		note(
			string.format(
				"burst of 12: %d failed, finished over %d ticks, the last after %d",
				failed,
				spread,
				last
			)
		)
		check("2 a burst of 12 gates all work", failed == 0, failed)
		-- 12 statements of 1.2 ms or more can't all run in one tick's 4 ms, even if the timing
		-- above was off by half
		check("2 the burst spreads over more than one tick", spread >= 2, spread)

		-- 3. A gate pulsed every tick doesn't keep another from running
		local hot, cold = burst[1], burst[2]
		cold.g.Error = "\1pending"
		local coldAt = nil
		for tick = 1, 60 do
			hot.t:Exec()
			if tick == 3 then
				cold.t:Exec()
			end
			task.wait()
			if tick > 3 and not coldAt and cold.g.Error ~= "\1pending" then
				coldAt = tick - 3
			end
		end
		note(
			string.format(
				"a gate pulsed once beside one pulsed every tick ran after %s ticks",
				tostring(coldAt)
			)
		)
		check(
			"3 a gate beside a hot one runs",
			coldAt ~= nil and coldAt <= 4 and cold.g.Error == "",
			coldAt
		)
	end)
	if not ok then
		check("driver", false, e)
	end
	OQ.done = true
end)
return "started"
