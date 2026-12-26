-- Prepended by run.mjs to every test script: sql's API as Database, and lib_helpers'
-- test rig (see its docs/testing.md) to place and wire bricks in a test area far above the
-- world (Z = 60000). trigger(c, x, y) places a base gate whose Exec() pulses c's Exec.
local Database = require("@sql/server/api")
local Test = require("@lib_helpers/server/test")
local Z = 60000
local rig = Test.rig(Z)
local grid = rig.grid
local compOf, wire, trigger = Test.component, rig.wire, rig.trigger
local function at(x, y, z)
	return rig.at(x, y or 0, z)
end
local function place(name, x, y, z, size)
	return rig.brick(name, x, y or 0, z, size)
end
local function portNames(list)
	local t = {}
	for _, p in list do
		table.insert(t, tostring(p.name))
	end
	return table.concat(t, ",")
end
local function num(v)
	if typeof(v) == "integer" then
		return integer.tonumber(v)
	end
	return v
end
local out = {}
local function say(...)
	local t = {}
	for i = 1, select("#", ...) do
		t[i] = tostring((select(i, ...)))
	end
	table.insert(out, table.concat(t, " "))
end

-- A SQL Table gate at (x, y) and its storage Map Var at (x, y + 10), whose value is value
-- ({} by default). Sets TableName to name and wires the gate to the SQL Database gate hub
-- when they are given. Returns the gate and the Map Var.
local function tableGate(hub, x, y, name, value)
	local tg = compOf(place("sql:table_gate", x, y), "sql:table")
	local m = compOf(place("B_1x1_Gate_Variable_Map", x, y + 10), "MapVar")
	m.value = value or {}
	if name then
		tg.TableName = name
	end
	if hub then
		wire(hub, "database", tg, "Database")
	end
	wire(m, "mapVarRef", tg, "Storage")
	return tg, m
end

-- Pulses gate through trig, with its Error set to "\1pending" first, and waits up to 120
-- ticks for Error to change. Gives Error, or "timeout". Call it from a task.
local function fireGate(gate, trig)
	gate.Error = "\1pending"
	trig:Exec()
	for _ = 1, 120 do
		task.wait()
		if gate.Error ~= "\1pending" then
			return gate.Error
		end
	end
	return "timeout"
end

-- For the gate runners (gates_run.luau, client_run.luau), which keep their state in the
-- global QA.

-- Clears row y and builds the rig a gate runner drives there: a SQL Database gate, a SQL
-- Table gate for each of C.tables, and a SQL Query (Advanced) gate with its Parameters
-- Array Var, Named Parameters Map Var, four Column Array Vars, Row Map Var and trigger.
-- Returns hub, q, pa, nm, cols, rowm and trig.
local function queryRig(C, y)
	for _, b in grid:InBox(Vector3i(-50, y - 20, Z - 50), Vector3i(800, y + 30, Z + 50), 0) do
		b:Delete()
	end
	local hub = compOf(place("sql:database_gate", 0, y), "sql:database")
	for k, name in C.tables do
		-- from the tenth on, past the query gates
		tableGate(hub, if k < 10 then 20 * k else 400 + 20 * k, y, name)
	end
	local q = compOf(place("sql:query_gate", 200, y), "sql:query")
	local pa = compOf(place("B_1x1_Gate_Variable_Array", 220, y), "Array")
	local nm = compOf(place("B_1x1_Gate_Variable_Map", 240, y), "MapVar")
	local cols = {}
	for i = 1, 4 do
		cols[i] = compOf(place("B_1x1_Gate_Variable_Array", 240 + 20 * i, y), "Array")
		wire(cols[i], "arrayVarRef", q, "Column" .. i)
	end
	local rowm = compOf(place("B_1x1_Gate_Variable_Map", 340, y), "MapVar")
	wire(hub, "database", q, "Database")
	wire(pa, "arrayVarRef", q, "Parameters")
	wire(nm, "mapVarRef", q, "NamedParameters")
	wire(rowm, "mapVarRef", q, "Row")
	return hub, q, pa, nm, cols, rowm, trigger(q, 360, y)
end

-- Ends the run: marks QA done and stops its task, QA.handle.
local function finishQA()
	QA.done = true
	if QA.handle then
		pcall(task.cancel, QA.handle)
	end
end

-- A corpus statement's parameters split into the list and the named ones.
local function splitParams(st)
	local list, named = {}, {}
	for k, v in st[2] or {} do
		if type(k) == "number" then
			list[k] = v
		else
			named[k] = v
		end
	end
	return list, named
end

-- Parameters as a single-typed Array Var or Map Var can hold them: when they hold NULL or
-- mixed types, every value becomes text and NULL empty text.
local function wireable(list)
	local k1, mixed, hasNull = nil, false, false
	for _, v in list do
		if v == Database.NULL then
			hasNull = true
		elseif k1 == nil then
			k1 = typeof(v)
		elseif typeof(v) ~= k1 then
			mixed = true
		end
	end
	if not (mixed or hasNull) then
		return list
	end
	local res = {}
	for k, v in list do
		res[k] = if v == Database.NULL then "" else Database.textOf(v)
	end
	return res
end

-- What a list of n values becomes on a single-typed wire: NULL is the type's zero value,
-- mixed types become text.
local function expectList(vals, n)
	local NULL = Database.NULL
	local k1, mixed = nil, false
	for i = 1, n do
		local v = vals[i]
		if v ~= NULL then
			local k = Database.kindOf(v)
			if k1 == nil then
				k1 = k
			elseif k ~= k1 then
				mixed = true
			end
		end
	end
	local res = {}
	for i = 1, n do
		local v = vals[i]
		if k1 == nil then
			res[i] = ""
		elseif mixed then
			res[i] = if v == NULL then "" else Database.textOf(v)
		elseif v == NULL then
			res[i] = ({
				integer = 0i,
				real = 0,
				text = "",
				boolean = false,
				vector = Vector3(0, 0, 0),
				color = Color(0, 0, 0, 0),
			})[k1]
		else
			res[i] = v
		end
	end
	return res
end

-- A value in a difference line: NULL, or its type and text.
local function showValue(v)
	if v == Database.NULL then
		return "NULL"
	end
	return typeof(v) .. ":" .. tostring(v)
end

-- Compares the rows of an API result with the four Column Array Vars cols: adds a line to
-- d for each column that differs, and counts the cells read into QA.cells.
local function compareColumns(d, res, cols)
	local data = res.data
	for c = 1, 4 do
		local vals = {}
		for r, row in data do
			vals[r] = if c <= #res.columns then row[c] else Database.NULL
		end
		local want = expectList(vals, #data)
		local got = cols[c].value
		QA.cells += #got
		local bad = #got ~= #want
		for r = 1, math.max(#got, #want) do
			if not bad and not Test.eq(want[r], got[r]) then
				bad = r
			end
		end
		if bad then
			local r = if bad == true then 1 else bad
			table.insert(
				d,
				string.format(
					"Column%d len %d vs %d, at %d %s vs %s",
					c,
					#want,
					#got,
					r,
					showValue(want[r]),
					showValue(got[r])
				)
			)
		end
	end
end

-- Compares the first row of an API result with the Row Map Var rowVar, which holds its
-- columns that aren't NULL: adds a line to d for each difference, and counts the keys read
-- into QA.rowKeys.
local function compareRow(d, res, rowVar)
	local first = res.data and res.data[1]
	local wantRow = {}
	if first then
		local vals, names = {}, {}
		for c, name in res.columns do
			if first[c] ~= Database.NULL then
				table.insert(vals, first[c])
				table.insert(names, name)
			end
		end
		local typed = expectList(vals, #vals)
		for k, name in names do
			wantRow[name] = typed[k]
		end
	end
	local gotRow = rowVar.value
	for _ in gotRow do
		QA.rowKeys += 1
	end
	for k, v in wantRow do
		if not Test.eq(v, gotRow[k]) then
			table.insert(d, "Row[" .. k .. "] " .. showValue(v) .. " vs " .. showValue(gotRow[k]))
		end
	end
	for k in gotRow do
		if wantRow[k] == nil then
			table.insert(d, "Row extra " .. tostring(k))
		end
	end
end
