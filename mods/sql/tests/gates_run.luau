-- Drives one corpus schema through the four query gates, one statement per few ticks, and
-- compares every gate output with the Lua API run on the same parameters. Statements go to
-- the gates in turn (every statement to every gate when ALL_KINDS is set). Each gate's Exec
-- Out pushes its Failed output into an Array Var, which checks that Exec Out fires exactly
-- once per run and that Failed is final when it does. A SQL Trigger gate watches each table,
-- and what they fire is compared with the Lua API's onChange. Sets the global QA.
local NULL = Database.NULL
local C = CORPUS(NULL)
local Y = 1000 + SCHEMA * 60
local hub, q, pa, nm, cols, rowm, trig = queryRig(C, Y)
local ref = Database.memory()
local ALL = (ALL_KINDS == true)

-- Exec Out pushes Failed into an Array Var.
local function pushRig(g, x)
	local arr = compOf(place("B_1x1_Gate_Variable_Array", x, Y + 20), "Array")
	local push = compOf(place("B_1x1_Gate_Exec_ArrayVar_Push", x + 20, Y + 20), "ArrayVarPush")
	arr.value = {}
	wire(g, "ExecOut", push, "exec")
	wire(g, "Failed", push, "value")
	wire(arr, "arrayVarRef", push, "arrayVarRef")
	return arr
end
local simple = compOf(place("sql:query_simple_gate", 400, Y), "sql:query_simple")
local one = compOf(place("sql:query_one_gate", 460, Y), "sql:query_one")
local oneadv = compOf(place("sql:query_one_advanced_gate", 520, Y), "sql:query_one_advanced")
local rowOne = compOf(place("B_1x1_Gate_Variable_Map", 560, Y), "MapVar")
for _, g in { simple, one, oneadv } do
	wire(hub, "database", g, "Database")
end
wire(pa, "arrayVarRef", oneadv, "Parameters")
wire(nm, "mapVarRef", oneadv, "NamedParameters")
wire(rowOne, "mapVarRef", oneadv, "Row")
local KINDS = {
	{ name = "adv", gate = q, trig = trig, pushes = pushRig(q, 200), runs = 0 },
	{
		name = "simple",
		gate = simple,
		trig = trigger(simple, 420, Y),
		pushes = pushRig(simple, 400),
		runs = 0,
	},
	{ name = "one", gate = one, trig = trigger(one, 480, Y), pushes = pushRig(one, 460), runs = 0 },
	{
		name = "oneadv",
		gate = oneadv,
		trig = trigger(oneadv, 540, Y),
		pushes = pushRig(oneadv, 520),
		runs = 0,
	},
}
-- Each table's SQL Trigger gate pushes its outputs into Array Vars, above and below it.
local WATCHED = {}
for k, name in C.tables do
	local x, y = if k < 10 then 20 * k else 400 + 20 * k, Y + 20
	local g = compOf(place("sql:trigger_gate", x, y), "sql:trigger")
	g.Table = name
	wire(hub, "database", g, "Database")
	local entry = { name = name, gate = g, want = {}, got = {} }
	for i, port in { "Event", "Rows", "RowId" } do
		local arr = compOf(place("B_1x1_Gate_Variable_Array", x, y, Z - 10 * i), "Array")
		local push =
			compOf(place("B_1x1_Gate_Exec_ArrayVar_Push", x, y, Z + 10 * i), "ArrayVarPush")
		-- an empty Array Var holds numbers, so Event's starts with a text
		arr.value = if port == "Event" then { "" } else {}
		wire(g, "ExecOut", push, "exec")
		wire(g, port, push, "value")
		wire(arr, "arrayVarRef", push, "arrayVarRef")
		entry.got[i] = arr
	end
	ref:table(name):onChange(function(event, rows)
		table.insert(entry.want, string.format("%s %d %s", event, #rows, tostring(rows[1].id)))
	end)
	table.insert(WATCHED, entry)
end
-- The Param inputs are text: list parameters 1 to 8 as text, NULL as empty text.
local function slotParams(list)
	local out = {}
	for k = 1, 8 do
		local v = list[k]
		out[k] = if v == nil or v == NULL
			then ""
			elseif type(v) == "string" then v
			else Database.textOf(v)
	end
	return out
end

QA = {
	cells = 0,
	rowKeys = 0,
	errs = 0,
	done = false,
	diffs = {},
	n = 0,
	ok = 0,
	ticks = 0,
	schema = SCHEMA,
	maxTicks = 0,
	pushes = 0,
	values = 0,
	fired = 0,
	kinds = { adv = 0, simple = 0, one = 0, oneadv = 0 },
}
local i, state, wait = 0, "fire", 0
local runIdx = 0
local kind
local cur
local function compareCommon(d, okR)
	local g = kind.gate
	if g.Failed ~= not okR then
		table.insert(d, "Failed " .. tostring(g.Failed) .. " vs " .. tostring(not okR))
	end
	local got = kind.pushes.value
	QA.pushes += 1
	if #got ~= kind.runs then
		table.insert(d, string.format("Exec Out fired %d times in %d runs", #got, kind.runs))
	else
		-- an empty Array Var holds numbers, so the pushed booleans come back as 0 and 1
		local v = got[#got]
		if typeof(v) == "integer" then
			v = integer.tonumber(v)
		end
		if type(v) == "number" then
			v = v ~= 0
		end
		if v ~= not okR then
			table.insert(
				d,
				"Failed when Exec Out fired " .. tostring(got[#got]) .. " vs " .. tostring(not okR)
			)
		end
	end
end
local function compareOne(d, okR, res)
	local g = kind.gate
	local first = res.data and res.data[1]
	if g.Found ~= (first ~= nil) then
		table.insert(d, "Found " .. tostring(g.Found))
	end
	if kind.name == "one" then
		for c = 1, 8 do
			local v = if first and c <= #res.columns then first[c] else NULL
			local want = if v == NULL then "" else Database.textOf(v)
			QA.values += 1
			if g["Value" .. c] ~= want then
				table.insert(
					d,
					string.format("Value%d '%s' vs '%s'", c, want, tostring(g["Value" .. c]))
				)
			end
		end
		return
	end
	local val = if first and first[1] ~= NULL then Database.textOf(first[1]) else ""
	if g.Value ~= val then
		table.insert(d, "Value '" .. val .. "' vs '" .. tostring(g.Value) .. "'")
	end
	compareRow(d, res, rowOne)
end
local function compare()
	local s = cur
	-- as a gate runs it: one statement, and no transaction statements
	local okR, res, at = ref:try(s.sql, s.params, { oneStatement = true })
	local d = {}
	local err = kind.gate.Error
	compareCommon(d, okR)
	-- the characters before the error, or -1
	local errorAt = if at then utf8.len(s.sql, 1, at - 1) else -1
	if integer.tonumber(kind.gate.ErrorPosition) ~= errorAt then
		table.insert(d, `ErrorPosition {errorAt} vs {kind.gate.ErrorPosition}`)
	end
	if okR ~= (err == "") then
		table.insert(
			d,
			"ok "
				.. tostring(okR)
				.. " vs gate error '"
				.. err
				.. "'"
				.. (if okR then "" else " (ref: " .. res .. ")")
		)
	elseif not okR then
		QA.errs += 1
		if err ~= res then
			table.insert(d, "error '" .. res .. "' vs '" .. err .. "'")
		end
	elseif kind.name == "one" or kind.name == "oneadv" then
		compareOne(d, okR, res)
	else
		local q = kind.gate
		local data = res.data
		local rc = if data then #data else 0
		if integer.tonumber(q.RowCount) ~= rc then
			table.insert(d, "RowCount " .. rc .. " vs " .. tostring(q.RowCount))
		end
		if integer.tonumber(q.Changes) ~= res.changes then
			table.insert(d, "Changes " .. res.changes .. " vs " .. tostring(q.Changes))
		end
		if integer.tonumber(q.LastInsertId) ~= integer.tonumber(res.lastInsertId) then
			table.insert(d, "LastInsertId")
		end
		local first = data and data[1]
		local val = if first and first[1] ~= NULL then Database.textOf(first[1]) else ""
		if q.Value ~= val then
			table.insert(d, "Value '" .. val .. "' vs '" .. tostring(q.Value) .. "'")
		end
		if kind.name == "simple" then
			-- no wired variables
		elseif data then
			compareColumns(d, res, cols)
			compareRow(d, res, rowm)
		else
			-- a statement with no result rows empties the columns and the row
			for c = 1, 4 do
				if #cols[c].value ~= 0 then
					table.insert(d, "Column" .. c .. " not emptied")
				end
				QA.cells += 1
			end
			if next(rowm.value) ~= nil then
				table.insert(d, "Row not emptied")
			end
		end
	end
	if #d > 0 then
		table.insert(
			QA.diffs,
			string.format(
				"[%d:%d %s] %s\n    %s",
				SCHEMA,
				i,
				kind.name,
				s.sql,
				table.concat(d, "; ")
			)
		)
	else
		QA.ok += 1
	end
end
-- What a table's SQL Trigger gate fired, as the lines in its want.
local function firedBy(entry): { string }
	local events, rows, ids = entry.got[1].value, entry.got[2].value, entry.got[3].value
	local lines = {}
	for k = 1, math.max(#events - 1, #rows, #ids) do
		lines[k] = `{events[k + 1]} {num(rows[k] or -1)} {num(ids[k] or -1)}`
	end
	return lines
end
-- Compares the SQL Trigger gates with onChange once the last changes have gone through.
local function compareFired()
	for _ = 1, 60 do
		task.wait()
	end
	for _, entry in WATCHED do
		local got, want = firedBy(entry), entry.want
		local err = if ref:try(`SELECT 1 FROM "{entry.name}"`)
			then ""
			else "no such table: " .. entry.name
		QA.n += 1
		QA.fired += #got
		if table.concat(got, "\n") == table.concat(want, "\n") and entry.gate.Error == err then
			QA.ok += 1
			continue
		end
		local at = 1
		while got[at] and got[at] == want[at] do
			at += 1
		end
		table.insert(
			QA.diffs,
			string.format(
				"[%d trigger on %s] fired %d times vs %d, at %d %s vs %s, Error '%s' vs '%s'",
				SCHEMA,
				entry.name,
				#want,
				#got,
				at,
				tostring(want[at]),
				tostring(got[at]),
				err,
				entry.gate.Error
			)
		)
	end
	QA.done = true
end
QA.handle = task.every(0, function()
	local okStep, e = pcall(function()
		QA.ticks += 1
		if state == "fire" then
			runIdx += 1
			local ki
			if ALL then
				i = (runIdx - 1) // 4 + 1
				ki = (runIdx - 1) % 4 + 1
			else
				i = runIdx
				ki = (runIdx - 1) % 4 + 1
			end
			kind = KINDS[ki]
			local st = C.stmts[i]
			if not st then
				state = "over"
				task.spawn(function()
					local okEnd, e = pcall(compareFired)
					if not okEnd then
						table.insert(QA.diffs, "trigger gates: " .. tostring(e))
						QA.n += 1
						QA.done = true
					end
				end)
				pcall(task.cancel, QA.handle)
				return
			end
			local list, named = splitParams(st)
			local g = kind.gate
			local params = {}
			if kind.name == "simple" or kind.name == "one" then
				params = slotParams(list)
				for k = 1, 8 do
					g["Param" .. k] = params[k]
				end
			else
				pa.value = wireable(list)
				nm.value = wireable(named)
				for k, v in pa.value do
					params[k] = v
				end
				for k, v in nm.value do
					params[k] = v
				end
			end
			cur = { sql = st[1], params = params }
			g.SQL = st[1]
			g.Error = "\1pending"
			kind.runs += 1
			QA.kinds[kind.name] += 1
			kind.trig:Exec()
			state, wait = "wait", 0
		elseif state == "settle" then
			-- a few more ticks, so a late or second Exec Out would show
			wait += 1
			if wait >= 3 then
				compare()
				state = "fire"
			end
		else
			wait += 1
			if kind.gate.Error ~= "\1pending" then
				QA.n += 1
				QA.maxTicks = math.max(QA.maxTicks, wait)
				state, wait = "settle", 0
			elseif wait > 120 then
				table.insert(QA.diffs, string.format("[%d:%d] timeout: %s", SCHEMA, i, cur.sql))
				QA.n += 1
				state = "fire"
			end
		end
	end)
	if not okStep then
		table.insert(QA.diffs, string.format("[%d:%d] driver error %s", SCHEMA, i, tostring(e)))
		finishQA()
	end
end)
return "started"
