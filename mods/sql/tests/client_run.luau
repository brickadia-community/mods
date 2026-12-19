-- Drives one corpus schema through a Query gate, one statement per few ticks, and compares
-- every gate output with the Lua API run on the same parameters. Sets the global QA.
local NULL = Database.NULL
local C = CORPUS(NULL)
local Y = 1000 + SCHEMA * 60
local hub, q, pa, nm, cols, rowm, trig = queryRig(C, Y)
local cg = compOf(place("sql_test:client_gate", 400, Y), "sql_test:client")
wire(hub, "database", cg, "Target")
wire(pa, "arrayVarRef", cg, "Parameters")
local trig2 = trigger(cg, 420, Y)
-- Database.attach gives the client mod and sql's gates the same database object for
-- the hub, so one reference database, and one last insert id, stands for both
local ref = Database.memory()
local refB = ref
QA_CLIENT = 0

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
}
local i, state, wait = 0, "fire", 0
local cur
local function compareClient()
	local s = cur
	local want = ENCODE(Database, refB:try(s.sql, s.params))
	QA_CLIENT += 1
	if cg.Result ~= want then
		table.insert(
			QA.diffs,
			string.format(
				"[%d:%d] client %s\n    want %s\n    got  %s",
				SCHEMA,
				i,
				s.sql,
				want:sub(1, 300),
				tostring(cg.Result):sub(1, 300)
			)
		)
	else
		QA.ok += 1
	end
end
local function compare()
	local s = cur
	-- as a gate runs it: one statement, and no transaction statements
	local okR, res = ref:try(s.sql, s.params, { oneStatement = true })
	local d = {}
	local err = q.Error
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
	else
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
		if data then
			compareColumns(d, res, cols)
			compareRow(d, res, rowm)
		end
	end
	if #d > 0 then
		table.insert(
			QA.diffs,
			string.format("[%d:%d] %s\n    %s", SCHEMA, i, s.sql, table.concat(d, "; "))
		)
	else
		QA.ok += 1
	end
end
QA.handle = task.every(0, function()
	local okStep, e = pcall(function()
		QA.ticks += 1
		if state == "fire" then
			i += 1
			local st = C.stmts[i]
			if not st then
				return finishQA()
			end
			local list, named = splitParams(st)
			pa.value = wireable(list)
			nm.value = wireable(named)
			local params = {}
			for k, v in pa.value do
				params[k] = v
			end
			for k, v in nm.value do
				params[k] = v
			end
			local viaClient = i % 2 == 0 and next(named) == nil
			cur = { sql = st[1], params = params, client = viaClient }
			if viaClient then
				cg.SQL = st[1]
				cg.Result = "\1pending"
				trig2:Exec()
			else
				q.SQL = st[1]
				q.Error = "\1pending"
				trig:Exec()
			end
			state, wait = "wait", 0
		else
			wait += 1
			if
				(cur.client and cg.Result ~= "\1pending")
				or (not cur.client and q.Error ~= "\1pending")
			then
				QA.n += 1
				QA.maxTicks = math.max(QA.maxTicks, wait)
				if cur.client then
					compareClient()
				else
					compare()
				end
				state = "fire"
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
