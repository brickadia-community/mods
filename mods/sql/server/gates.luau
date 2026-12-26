--!nonstrict
-- The sql gates. The query and row gates and SQL Quote Name run through lib_helpers'
-- gate runner; SQL Database and SQL Table keep their outputs up to date by polling, since a
-- change inside a wired Map Var doesn't run a gate. The rows live in the Map Vars and SQL
-- Table Storage bricks wired to the SQL Table gates; a SQL Table Storage brick's Storage
-- output is the brick itself.
--
-- An exec gate's call reads its inputs and wired variables and queues a deferred run
-- (kit:later): statements write Map Vars, which the game refuses inside an Execute handler.
-- The queue runs oldest first on the deferred step and then every tick, in budgetMs() of
-- database time per tick that all the gates and the table polls share; time a run goes
-- past it is taken from the next ticks. A statement gets what is left of the tick; one that
-- stops at that limit having had less than the whole budget, or at the time limit, waits
-- and runs once more, first on a fresh tick, so a busy tick doesn't make it fail. A new
-- pulse replaces a gate's waiting run, which then goes to the back of the queue.
--
-- The budget is also a share of lib_helpers' time pool for all mods: runs and polls stop
-- for the tick when the pool has nothing left, except that a statement that runs once more
-- on a fresh tick still gets the whole budgetMs(). The SQL Limits rule sets it (see
-- rule.luau).
--
-- SQL Trigger gates run by themselves: db_triggers.luau hands each the changes of its table, and
-- every tick goes through the ones that have any, which share the same budget with the queue
-- (see "SQL Trigger gates" below).

local Database = require("./api")
local Specs = require("../define/gate_specs")

local Gates = {}

local Limits = require("./rule")
-- database time per tick for all gates and polls together, in milliseconds
local function budgetMs(): number
	return Limits().tickMs
end
local MIN_STATEMENT_MS = 0.25 -- the least time limit a statement gets
local MAX_WAITING = 10000 -- most runs waiting at once; more fail
local POLL_SECONDS = 0.2 -- how often a changing table is read
-- An idle table is read less and less often, up to every IDLE_SECONDS, plus a second for
-- each IDLE_ENTRIES Map Var entries, and never less often than every LONGEST_SECONDS.
local IDLE_SECONDS = 2
local IDLE_ENTRIES = 200
local LONGEST_SECONDS = 10
-- A SQL Database gate whose outputs stay the same is read less and less often, up to every
-- IDLE_SECONDS, and again in the next round after a run through it, a table's poll that
-- finds a change, or a SQL Table gate placed or removed.
local MAX_TEXT = 32768 -- the most bytes a text field keeps
-- The most SQL Table and SQL Database gates of one owner whose outputs are kept up to date,
-- the most SQL Trigger gates that watch their table, and the lower caps of a restricted owner
-- (see lib_helpers' enforceLimits); the others wait until one of that owner's goes
local OWNER_TABLES, RESTRICTED_TABLES = 256, 64
local OWNER_DATABASES, RESTRICTED_DATABASES = 64, 16
local OWNER_TRIGGERS, RESTRICTED_TRIGGERS = 256, 64
local HELD_SECONDS = 10 -- how often the gates past their owner's cap try again
-- gates the checks for removed gates and the gates held back go through per tick
local SWEEP_STEP = 256

local Helpers, kit, ticker, log
-- from start: the queue's and the polls' share of lib_helpers' time pool
local share

local function arrayValue(v)
	if v ~= nil and Database.typeName(v) == "ArrayVar" then
		return v.value
	end
	return nil
end

local function isMap(v): boolean
	return v ~= nil and Database.typeName(v) == "MapVar"
end

local ZERO = {
	integer = integer.create(0),
	real = 0,
	text = "",
	boolean = false,
	vector = Vector3(0, 0, 0),
	color = Color(0, 0, 0, 0),
}

-- A list of values as one wire type: the type of the first non-NULL value, or text when the
-- values mix types. NULL becomes that type's zero value.
local function oneType(values, n: number)
	local kind, mixed = nil, false
	for i = 1, n do
		local v = values[i]
		if v ~= Database.NULL then
			local k = Database.kindOf(v)
			if kind == nil then
				kind = k
			elseif k ~= kind then
				mixed = true
			end
		end
	end
	local out = table.create(n)
	if kind == nil then
		for i = 1, n do
			out[i] = ""
		end
		return out
	end
	if mixed then
		for i = 1, n do
			local v = values[i]
			out[i] = if v == Database.NULL then "" else Database.textOf(v)
		end
		return out
	end
	local zero = ZERO[kind]
	for i = 1, n do
		local v = values[i]
		if v == Database.NULL then
			out[i] = zero
		else
			out[i] = v
		end
	end
	return out
end
Gates.oneType = oneType

-- The first row as column name -> value: NULL columns left out, mixed types as text.
local function rowMap(columns, row)
	local vals, names = {}, {}
	for i, name in columns do
		if row[i] ~= Database.NULL then
			table.insert(vals, row[i])
			table.insert(names, name)
		end
	end
	local typed = oneType(vals, #vals)
	local out = {}
	for i, name in names do
		out[name] = typed[i]
	end
	return out
end
Gates.rowMap = rowMap

local function column(res, i: number)
	local data = res.data or {}
	local vals = table.create(#data)
	for r, row in data do
		vals[r] = if i <= #res.columns then row[i] else Database.NULL
	end
	return oneType(vals, #data)
end
Gates.column = column

local function textValue(v): string
	if v == nil or v == Database.NULL then
		return ""
	end
	return Database.textOf(v)
end

-- Text a string field takes: no NUL character, valid UTF-8 and no encoded surrogate. A
-- result repeats values (one parameter in every row, say), so each distinct string is
-- checked once and its answer kept in memo.
local function fieldSafe(s: string, memo): boolean
	local known = memo[s]
	if known == nil then
		known = Helpers.isFieldText(s)
		memo[s] = known
	end
	return known
end

local UNSAFE = "%s can't hold the result: it has a NUL character or bytes "
	.. "that aren't UTF-8;\nleave that value out of the result"

-- Checks every text a run would write, outputs and variables, before the first write, so a
-- run that can't write all of them fails with its outputs as they were. Returns the reason,
-- or nil when all of it can be written.
local function unsafeText(info, values, writes): string?
	local memo = {}
	for name, v in values do
		if type(v) == "string" and not fieldSafe(v, memo) then
			return string.format(UNSAFE, info.display[name] or name)
		end
	end
	for _, w in writes do
		for k, v in w[2] do
			if
				(type(k) == "string" and not fieldSafe(k, memo))
				or (type(v) == "string" and not fieldSafe(v, memo))
			then
				return string.format(UNSAFE, w[3])
			end
		end
	end
	return nil
end

-- Text for an Error output: what lib_helpers' fieldText makes of it (NUL characters and
-- bytes that aren't UTF-8 become U+FFFD, cut to what a field keeps), or a fixed message.
local UNWRITABLE = "the error couldn't be written to Error"
local function errorField(s: string): string
	if Helpers and Helpers.fieldText then
		local ok, text = pcall(Helpers.fieldText, s)
		if ok and type(text) == "string" then
			return text
		end
	elseif #s <= MAX_TEXT and fieldSafe(s, {}) then
		return s
	end
	return UNWRITABLE
end

-- Writes one output on its own, so a refused write leaves the others to be written.
local function setField(c, name: string, v)
	return (pcall(Helpers.set, c, name, v))
end

local function setError(c, text: string)
	if not setField(c, "Error", errorField(text)) then
		setField(c, "Error", UNWRITABLE)
	end
end

-- Error Position when the last run worked, or its error has no place in the SQL: what the
-- game's Find in String gives for text it can't find.
local NO_POSITION = -1

-- Error Position for an error at byte at (from 1) of sql, or nil: the characters before it, as
-- the game's text logic gates count them.
local function charsBefore(sql: string, at: number?): number?
	if not at then
		return nil
	end
	return utf8.len(sql, 1, at - 1) or at - 1
end
Gates.charsBefore = charsBefore

-- Writes a gate's Error Position, when it has one.
local function setPosition(c, info, position: number?)
	if info.position then
		setField(c, "ErrorPosition", position or NO_POSITION)
	end
end

local function hubOf(c)
	local hub = c.Database
	if Database.typeName(hub) ~= "sql:database" then
		return nil
	end
	return hub
end

local function tableOf(c)
	local t = c.Table
	if Database.typeName(t) ~= "sql:table" then
		return nil
	end
	return t
end

local PARAM_SLOTS = 8

-- Param 1 to Param 8 as the list part of the parameters. Every slot is text, so an empty
-- one is empty text; a ? past the eighth gets no value and is NULL.
local function slotParams(c)
	local params = table.create(PARAM_SLOTS)
	for i = 1, PARAM_SLOTS do
		local v = c["Param" .. i]
		params[i] = if type(v) == "string" then v else ""
	end
	return params
end

-- The Parameters array and Named Parameters map as one parameter table.
local function wiredParams(c)
	local params = {}
	local list = arrayValue(kit:var(c, "Parameters"))
	if list then
		for i, v in list do
			params[i] = v
		end
	end
	local named = kit:var(c, "NamedParameters")
	if isMap(named) then
		for k, v in named.value do
			if type(k) == "string" then
				params[k] = v
			end
		end
	end
	return params
end

-- Changes and Last Insert Id of a result.
local function changes(res)
	return { Changes = res.changes, LastInsertId = integer.tonumber(res.lastInsertId) }
end

local function counts(res)
	local first = res.data and res.data[1]
	local values = changes(res)
	values.RowCount = if res.data then #res.data else 0
	values.Value = if first then textValue(first[1]) else ""
	return values
end

-- Each exec gate: read(c) runs in the gate's call and keeps what the run needs (its inputs
-- and wired variables); run(job, opts) runs later, from the queue, and returns the outputs
-- and the variable writes, or false, why, whether a run on a fresh tick can get further, and
-- Error Position. A write is { variable, value, port name }.
local GATES = {}

local storageWrite

-- A query gate's statement: the outputs and Var writes its result gives are checked before
-- the statement's changes are kept, so a result the gate can't write changes nothing.
local function runSql(job, opts)
	if not job.hub then
		return false, "Database isn't wired to a SQL Database gate"
	end
	local o = table.clone(opts)
	o.checkResult = function(res)
		local values, writes = job.gate.outputs(job, res)
		local why = storageWrite(writes) or unsafeText(job.info, values, writes)
		-- the run writes these, so they are worked out and checked once
		job.checked = { res, values, writes, why == nil }
		return why
	end
	return Database.attach(job.hub):try(job.sql, job.params, o)
end

-- The run of a query gate: its statement, then its outputs.
local function queryRun(job, opts)
	job.checked = nil
	local ok, res, at = runSql(job, opts)
	if not ok then
		return false, res, false, charsBefore(job.sql, at)
	end
	local checked = job.checked
	job.checked = nil
	if checked and checked[1] == res then
		job.passed = checked[4]
		return checked[2], checked[3]
	end
	return job.gate.outputs(job, res)
end

GATES.query_simple = {
	read = function(c)
		return { hub = hubOf(c), sql = c.SQL, params = slotParams(c) }
	end,
	outputs = function(_, res)
		return counts(res), {}
	end,
	run = queryRun,
}

-- A SELECT's rows, RETURNING's included, are dropped: only the counts are output.
GATES.execute = {
	read = GATES.query_simple.read,
	outputs = function(_, res)
		return changes(res), {}
	end,
	run = queryRun,
}

local VALUE_SLOTS = 8

GATES.query_one = {
	read = GATES.query_simple.read,
	outputs = function(_, res)
		local first = res.data and res.data[1]
		local values = { Found = first ~= nil }
		for i = 1, VALUE_SLOTS do
			values["Value" .. i] = if first and i <= #res.columns then textValue(first[i]) else ""
		end
		return values, {}
	end,
	run = queryRun,
}

GATES.query_one_advanced = {
	read = function(c)
		return { hub = hubOf(c), sql = c.SQL, params = wiredParams(c), row = kit:var(c, "Row") }
	end,
	outputs = function(job, res)
		local first = res.data and res.data[1]
		local writes = {}
		if job.row then
			table.insert(
				writes,
				{ job.row, if first then rowMap(res.columns, first) else {}, "Row" }
			)
		end
		return { Found = first ~= nil, Value = if first then textValue(first[1]) else "" }, writes
	end,
	run = queryRun,
}

GATES.query = {
	read = function(c)
		local cols = {}
		for i = 1, 4 do
			cols[i] = kit:var(c, "Column" .. i) or false
		end
		return {
			hub = hubOf(c),
			sql = c.SQL,
			params = wiredParams(c),
			cols = cols,
			row = kit:var(c, "Row"),
		}
	end,
	outputs = function(job, res)
		local writes = {}
		-- a statement that returns no rows (INSERT, CREATE TABLE ...) empties them
		for i, a in job.cols do
			if a then
				table.insert(writes, { a, if res.data then column(res, i) else {}, "Column " .. i })
			end
		end
		if job.row then
			local first = res.data and res.data[1]
			table.insert(
				writes,
				{ job.row, if first then rowMap(res.columns, first) else {}, "Row" }
			)
		end
		return counts(res), writes
	end,
	run = queryRun,
}

local LOADING = "the table is still being read (%s of %s pages so far);\n"
	.. "run again once the SQL Table gate's Ready is true"

-- The database of a row gate's table and the table's name, or nil, the reason, and true
-- when the table is still being read. The read decodes within the run's time limit; a
-- table that changed a lot is read over several runs and polls.
local function tableDb(t, opts)
	if not t then
		return nil, "Table isn't wired to a SQL Table gate"
	end
	local mv = Database.storageOf(t)
	if not mv then
		return nil,
			"the SQL Table gate's Storage isn't wired\nto a Map Var or SQL Table Storage brick"
	end
	local info = Database.inspect(Database.storageFor(mv), false, opts.maxTime)
	if info.status == "loading" then
		local done, total = string.match(tostring(info.error), "(%d+) of (%d+) pages")
		return nil, string.format(LOADING, done or "0", total or "?"), true
	end
	if info.status ~= "ok" or not info.name then
		return nil, info.error or "the table is empty: run CREATE TABLE on it first"
	end
	return Database.attach(t), info.name
end

-- A row gate's statement gets what is left of the run's limit after reading the table.
local function rest(opts)
	local left = opts.maxTime - (os.clock() - opts.started) * 1000
	return { maxTime = math.max(left, MIN_STATEMENT_MS), oneStatement = true }
end

-- Table names only reach SQL through Database.quoteName.
local quoteName = Database.quoteName

GATES.get_row = {
	read = function(c)
		return { tbl = tableOf(c), key = c.Key, row = kit:var(c, "Row") }
	end,
	run = function(job, opts)
		local db, name, loading = tableDb(job.tbl, opts)
		if not db then
			return false, name, loading
		end
		local ok, res = db:try(
			"SELECT * FROM " .. quoteName(name) .. " WHERE rowid = ?",
			{ job.key },
			rest(opts)
		)
		if not ok then
			return false, res
		end
		local row = res.data[1]
		local writes = {}
		if job.row then
			table.insert(writes, { job.row, if row then rowMap(res.columns, row) else {}, "Row" })
		end
		return { Found = row ~= nil }, writes
	end,
}

GATES.set_row = {
	read = function(c)
		local values = {}
		local m = kit:var(c, "Row")
		if m then
			for k, v in m.value do
				values[tostring(k)] = v
			end
		end
		local key = c.Key
		if key == integer.create(0) then
			key = nil
		end
		return { tbl = tableOf(c), key = key, values = values }
	end,
	run = function(job, opts)
		local db, name, loading = tableDb(job.tbl, opts)
		if not db then
			return false, name, loading
		end
		local ok, id = db:table(name, rest(opts)):trySet(job.key, job.values)
		if not ok then
			return false, id
		end
		return {
			SavedKey = integer.tonumber(if typeof(id) == "integer" then id else integer.create(id)),
		}, {}
	end,
}

GATES.delete_row = {
	read = function(c)
		return { tbl = tableOf(c), key = c.Key }
	end,
	run = function(job, opts)
		local db, name, loading = tableDb(job.tbl, opts)
		if not db then
			return false, name, loading
		end
		local ok, res =
			db:try("DELETE FROM " .. quoteName(name) .. " WHERE rowid = ?", { job.key }, rest(opts))
		if not ok then
			return false, res
		end
		return { Found = res.changes > 0 }, {}
	end,
}

local COUNT_WHERE = "Where must be a condition alone:\nwith GROUP BY, HAVING, LIMIT, or "
	.. "another SELECT after it,\nthe count isn't the number of rows that match"

-- Whether sql, the statement Count Rows makes, counts the rows that match its condition:
-- one SELECT with nothing after WHERE. One that doesn't parse fails as it runs.
local function countOnly(sql: string, opts): boolean
	local ms = math.max(opts.maxTime - (os.clock() - opts.started) * 1000, MIN_STATEMENT_MS)
	local ok, st = pcall(Database.parse, sql, { n = 0, ms = ms, deadline = os.clock() + ms / 1000 })
	if not ok or type(st) ~= "table" then
		return true
	end
	return st.k == "select"
		and not st.compound
		and st.group == nil
		and st.having == nil
		and st.limit == nil
		and st.offset == nil
end

GATES.count_rows = {
	read = function(c)
		return { tbl = tableOf(c), where = c.Where }
	end,
	run = function(job, opts)
		local db, name, loading = tableDb(job.tbl, opts)
		if not db then
			return false, name, loading
		end
		local sql = "SELECT count(*) FROM " .. quoteName(name)
		local where, before = job.where, #sql
		if type(where) == "string" and string.find(where, "%S") then
			sql ..= " WHERE "
			before = #sql
			sql ..= where
			if not countOnly(sql, opts) then
				return false, COUNT_WHERE
			end
		end
		local ok, res, at = db:try(sql, nil, rest(opts))
		if not ok then
			-- an error in what comes before the condition has no place in Where
			local inWhere = if at and at > before then at - before else nil
			return false, res, false, charsBefore(where, inWhere)
		end
		local row = res.data and #res.data == 1 and res.data[1]
		local n = row and row[1]
		if typeof(n) ~= "integer" then
			return false, COUNT_WHERE
		end
		return { Count = integer.tonumber(n) }, {}
	end,
}

Gates.GATES = GATES

-- Display names of each gate's ports, for the messages of unsafeText, and whether it has an
-- Error Position.
local INFO = {}
Gates.INFO = INFO
for _, g in Specs do
	local display = {}
	for _, p in g.ports do
		display[p.name] = p.display
	end
	INFO[g.id] = { display = display, position = display.ErrorPosition ~= nil }
end

-- The run queue ---------------------------------------------------------------------------

local queue, head = {}, 1
-- runs in the queue that can still run: a run a newer pulse replaced, or one whose gate
-- is gone, stays in the queue until the queue passes it, but no longer counts
local live = 0
local used = 0 -- milliseconds used this tick, with what earlier ticks went past the budget
local deferred = false

local function waiting(): number
	return live
end
Gates.waiting = waiting

-- A run leaves the count once: when it ends, is replaced, or is found gone.
local function retire(job)
	if job.counted then
		job.counted = false
		live -= 1
	end
end

local function ended(job): boolean
	if job.stopped or not job.run:active() then
		retire(job)
		return true
	end
	return false
end

-- Drops the runs that ended from the queue, once it holds many more than can still run.
local function compact()
	local kept = {}
	for i = head, #queue do
		local job = queue[i]
		if not ended(job) then
			table.insert(kept, job)
		end
	end
	queue, head = kept, 1
end

local function spend(t0: number, owner: number?)
	local dt = os.clock() - t0
	used += dt * 1000
	if share then
		share:spend(dt, owner)
	end
end

-- milliseconds the shared pool has left for this tick
local function sharedMs(): number
	return if share then share:left() * 1000 else math.huge
end

-- A tick starts: it may use the budget less what the last tick went past it.
local function rollover()
	used = math.max(used - budgetMs(), 0)
end

local ON_STORAGE = "%s is wired to the storage of a table, which a gate never writes to;\n"
	.. "wire it to a Map Var of its own"

-- The reason a run can't write its Vars when one of them holds a table, or nil.
function storageWrite(writes): string?
	for _, w in writes do
		if Database.isTableStorage(w[1]) then
			return string.format(ON_STORAGE, w[3])
		end
	end
	return nil
end
Gates.storageWrite = storageWrite

-- The reason a gate's run would write a Var that holds a table, from what its call read: a
-- Row port (the Column ports take Array Vars, which never hold one).
local function storageVars(job): string?
	if job.row and Database.isTableStorage(job.row) then
		return string.format(ON_STORAGE, "Row")
	end
	return nil
end
Gates.storageVars = storageVars

-- Writes each Var of a run; when one refuses its value, every one is emptied, but for one
-- that holds a table.
local function writeVars(writes)
	local ok, err = pcall(function()
		for _, w in writes do
			w[1].value = w[2]
		end
	end)
	if not ok then
		for _, w in writes do
			if not Database.isTableStorage(w[1]) then
				pcall(function()
					w[1].value = {}
				end)
			end
		end
	end
	return ok, err
end

-- Ends a run that failed; position is its Error Position, when the error has one.
local function failJob(job, err: string, position: number?)
	setPosition(job.c, job.info, position)
	job.run:fail(err)
end

local function runJob(job, limit: number): boolean
	-- set by a query gate's run whose outputs and writes were checked before its changes
	-- were kept
	job.passed = false
	local ok, values, writes, again, position =
		pcall(job.gate.run, job, { maxTime = limit, started = os.clock(), oneStatement = true })
	-- the run may have changed tables or read outside changes: their gates poll soon
	pcall(Gates.touched, job)
	if not ok then
		failJob(job, Database.errorText(values))
		return true
	end
	if values == false then
		local err = tostring(writes)
		-- one more try on a fresh tick: for a limit cut short by a busy tick, for the time
		-- limit, which a garbage collection step can take part of, and for a table still being
		-- read, which the whole budget reads further
		if
			not job.retried
			and (
				again
				or (
					string.find(err, "^query too large")
					and (limit < budgetMs() or string.find(err, "ran longer than", 1, true))
				)
			)
		then
			job.retried = true
			return false
		end
		failJob(job, err, position)
		return true
	end
	local bad = not job.passed and (storageWrite(writes) or unsafeText(job.info, values, writes))
	if bad then
		failJob(job, bad)
		return true
	end
	local wrote, err = writeVars(writes)
	if not wrote then
		failJob(job, Database.errorText(err))
		return true
	end
	setPosition(job.c, job.info, nil)
	job.run:finish(values, {})
	return true
end
Gates.runJob = runJob

-- Runs one job with a time limit in milliseconds: true when it ended, false when it stopped
-- at a limit and runs again on a fresh tick. The statement, the check of its text, the
-- writes to the Vars and outputs, and the touched tables all count against the budget.
local function step(job, limit: number): boolean
	local t0 = os.clock()
	local ok, ended = pcall(runJob, job, limit)
	spend(t0, job.owner)
	if not ok then
		pcall(failJob, job, Database.errorText(ended))
		return true
	end
	return ended
end

local function drain()
	while head <= #queue do
		local job = queue[head]
		if ended(job) then
			head += 1
			continue
		end
		local left = budgetMs() - used
		local shared = sharedMs()
		if not job.retried then
			left = math.min(left, shared)
		end
		-- a run that stopped at a short limit waits for a whole one
		if left <= 0 or (job.retried and used > 0) then
			break
		end
		if not step(job, math.max(left, MIN_STATEMENT_MS)) then
			break
		end
		retire(job)
		head += 1
	end
	if head > #queue then
		table.clear(queue)
		head = 1
	elseif head > 256 then
		queue = table.move(queue, head, #queue, 1, {})
		head = 1
	end
end

-- Runs the queue on this tick's deferred step, after the Execute handlers.
local function drainSoon()
	if deferred then
		return
	end
	deferred = true
	task.defer(function()
		deferred = false
		drain()
	end)
end

-- The call of each exec gate: reads what its run needs, then queues the run.
local function queued(id: string)
	local gate = GATES[id]
	local info = INFO[id]
	local function start(c)
		ticker:ensure()
		-- the runs of removed gates stop counting first: their onStop retires them
		if
			waiting() >= MAX_WAITING
			and not (kit.dropGone and kit:dropGone() and waiting() < MAX_WAITING)
		then
			return false, "Too many SQL gates are waiting for database time"
		end
		local job = gate.read(c)
		local onStorage = storageVars(job)
		if onStorage then
			return false, onStorage
		end
		job.c, job.gate, job.info, job.stopped, job.retried = c, gate, info, false, false
		job.owner = if Helpers.ownerOf then Helpers.ownerOf(c) else nil
		job.run = kit:later(c, function()
			job.stopped = true
			retire(job)
			-- the gate runner itself fails a run that a script reload stopped
			setPosition(c, info, nil)
		end)
		if #queue - head + 1 >= 2 * MAX_WAITING then
			compact()
		end
		table.insert(queue, job)
		job.counted = true
		live += 1
		drainSoon()
		return job.run
	end
	return function(c)
		local ok, run, why = pcall(start, c)
		if not ok or run == false then
			setPosition(c, info, nil)
		end
		if not ok then
			error(run, 0)
		end
		return run, why
	end
end

local function quoteNameGate(c)
	local name = c.Identifier
	if type(name) ~= "string" then
		name = ""
	end
	local quoted = quoteName(name)
	if #quoted > MAX_TEXT then
		return false,
			string.format(
				"the quoted name would be %d bytes, more than a text field keeps (%d)",
				#quoted,
				MAX_TEXT
			)
	end
	return { Quoted = quoted }
end

-- Table and SQL Database gates -------------------------------------------------------------

-- Their outputs follow their wires and storage. Each SQL Table gate reads its Map Var every
-- poll while it changes, and less often while it stays the same; a run of these gates makes
-- the tables it changed read on the next poll. A table too large to read in one go is read
-- further on every tick with what the runs and polls left, the one that waited longest
-- first. SQL Database gates use what the SQL Table gates last read. Polls take their time
-- from the same budget as the runs.
local tables, hubs = {}, {}
-- SQL Trigger gates (see further below)
local triggers = {}
local round = 0
-- hubs read before this round read again, as a table changed or was placed or removed
local wakeRound = 0
local lastRound = 0
local pollList, pollAt = {}, 1
local starved = false
-- Map Vars of SQL Table gates that were deleted or rewired: what was read from them is
-- dropped on the next tick when they are gone too
local orphans = {}
-- SQL Table gates whose table is being read, oldest first: each tick reads them further with
-- what is left of the budget
local loading = {}

local function alive(c): boolean
	return Helpers.alive(c)
end

-- Polled gates by owner, per kind ("table", "hub", or "trigger"), the owner
-- each polled gate counts for, and the gates past their owner's cap, { kind, gate, record }
-- in the order they came, with each one's entry by gate.
local polledBy = { table = {}, hub = {}, trigger = {} }
local countedFor = {}
local held, heldOf = {}, {}
local heldAt, heldFreed = 0, false

local HELD_TABLE = "This owner has too many SQL Table gates:\nthe outputs of at most %d "
	.. "are kept up to date"
local HELD_HUB = "This owner has too many SQL Database gates:\nthe outputs of at most %d "
	.. "are kept up to date"
local HELD_TRIGGER = "This owner has too many SQL Trigger gates:\nat most %d of them work"

-- PUBLIC (0), shared by scripts and by players allowed to paste without ownership, counts
-- as one restricted owner while limits apply, as lib_helpers counts it for memory.
local COUNT_PUBLIC = table.freeze({ countPublic = true })

-- The cap of gates of a kind for owner (an owner table index), or for c's owner when owner
-- isn't one.
local function capOf(kind: string, c, owner: any?): number
	local normal, restricted = OWNER_TABLES, RESTRICTED_TABLES
	if kind == "hub" then
		normal, restricted = OWNER_DATABASES, RESTRICTED_DATABASES
	elseif kind == "trigger" then
		normal, restricted = OWNER_TRIGGERS, RESTRICTED_TRIGGERS
	end
	return Helpers.limitFor(
		if type(owner) == "number" then owner else c,
		normal,
		restricted,
		COUNT_PUBLIC
	)
end
Gates.capOf = capOf

-- A polled gate is gone, or counts again: one of the gates held back may take its place.
-- A gate that isn't counted changes nothing.
local function release(kind: string, c)
	local owner = countedFor[c]
	if owner == nil then
		return
	end
	countedFor[c] = nil
	local by = polledBy[kind]
	local n = (by[owner] or 1) - 1
	by[owner] = if n > 0 then n else nil
	heldFreed = true
end

-- Counts a gate as polled when its owner has room for one more of its kind. A gate attached
-- again (after a content reload, say) counts once. An owner that can't be read, with a
-- lib_helpers that can't tell, counts as one.
local function admit(kind: string, c, rec): boolean
	release(kind, c)
	local by, owner = polledBy[kind], rec.owner or -1
	local n = by[owner] or 0
	if n >= capOf(kind, c, owner) then
		return false
	end
	by[owner] = n + 1
	countedFor[c] = owner
	return true
end

local function hold(kind: string, c, rec)
	local e = heldOf[c]
	if e then
		e[1], e[3] = kind, rec
	else
		e = { kind, c, rec }
		heldOf[c] = e
		table.insert(held, e)
	end
	local cap = capOf(kind, c, rec.owner)
	if kind == "table" then
		pcall(function()
			c.Table = c
		end)
		setField(c, "Ready", false)
		setField(c, "RowCount", 0)
		setError(c, string.format(HELD_TABLE, cap))
	elseif kind == "trigger" then
		setField(c, "Failed", false)
		setPosition(c, INFO.trigger, nil)
		setError(c, string.format(HELD_TRIGGER, cap))
	else
		pcall(function()
			c.Database = c
		end)
		setField(c, "TableCount", 0)
		setError(c, string.format(HELD_HUB, cap))
	end
end

-- Counts a placed gate as polled, or holds it back past its owner's cap: true when polled.
local function place(kind: string, c, rec): boolean
	if admit(kind, c, rec) then
		heldOf[c] = nil
		return true
	end
	hold(kind, c, rec)
	return false
end
Gates.place, Gates.release = place, release

-- A brick's owner can change (given to another player or to PUBLIC): a polled gate counts
-- for its owner of now, and is held back when that owner has no room. False when held back.
local function recount(kind: string, c, rec): boolean
	if not Helpers.ownerOf then
		return true
	end
	local now = Helpers.ownerOf(c)
	if now == rec.owner then
		return true
	end
	rec.owner = now
	if admit(kind, c, rec) then
		heldOf[c] = nil
		return true
	end
	if kind == "table" then
		tables[c] = nil
	elseif kind == "trigger" then
		Gates.dropTrigger(c)
	else
		hubs[c] = nil
	end
	hold(kind, c, rec)
	return false
end
Gates.recount = recount
Gates.SWEEP_STEP = SWEEP_STEP

-- Makes the gates use helpers in place of lib_helpers' (a stand-in that changes a few of its
-- functions): returns the one they used.
function Gates.swapHelpers(helpers)
	local was = Helpers
	Helpers = helpers
	return was
end

-- Makes the gates bill their work to share in place of their share of the gate time (a
-- stand-in that records what it is given): returns the one they used.
function Gates.swapShare(s)
	local was = share
	share = s
	return was
end

function Gates.isHeld(c): boolean
	return heldOf[c] ~= nil
end

-- Drops what sql keeps for a component that is gone. The game's Luau has no ephemerons,
-- so a weak-key entry whose value refers to its key would stay. A component that is gone
-- tests false, so these test for nil instead.
local function forget(c)
	if Database.forget then
		pcall(Database.forget, c)
	end
end

-- Set when a SQL Table, SQL Database, or SQL Trigger gate detached: the event doesn't say
-- which, so the next ticks look for the ones that are gone, SWEEP_STEP gates a tick, from a
-- list of the gates there were (sweeping, with sweepAt the next to look at). Each look is
-- billed to the gate's owner, and making the list to no owner.
local detached = false
local sweeping, sweepAt = nil, 1

-- the owner sql counted gate c for, or nil
local function keptOwner(c): number?
	local rec = tables[c] or hubs[c] or triggers[c]
	if rec then
		return rec.owner
	end
	local e = heldOf[c]
	return if e then e[3].owner else nil
end

local function sweepGone()
	if not sweeping then
		if not detached then
			return
		end
		local t0 = os.clock()
		detached = false
		sweeping, sweepAt = {}, 1
		for c in tables do
			table.insert(sweeping, c)
		end
		for c in hubs do
			table.insert(sweeping, c)
		end
		for c in triggers do
			table.insert(sweeping, c)
		end
		for c in heldOf do
			table.insert(sweeping, c)
		end
		spend(t0)
	end
	local last = math.min(sweepAt + SWEEP_STEP - 1, #sweeping)
	for i = sweepAt, last do
		local c = sweeping[i]
		local t0 = os.clock()
		local owner = keptOwner(c)
		if not alive(c) then
			local p = tables[c]
			if p then
				tables[c] = nil
				release("table", c)
				if p.mv ~= nil then
					table.insert(orphans, p.mv)
				end
			end
			if hubs[c] then
				hubs[c] = nil
				release("hub", c)
			end
			Gates.dropTrigger(c)
			-- its entry in held goes when admitHeld passes it
			heldOf[c] = nil
			forget(c)
		end
		spend(t0, owner)
	end
	sweepAt = last + 1
	if sweepAt > #sweeping then
		sweeping = nil
	end
end

local function forgetOrphans()
	if #orphans == 0 then
		return
	end
	for _, mv in orphans do
		if not alive(mv) then
			forget(mv)
		end
	end
	table.clear(orphans)
end

-- Milliseconds a poll may decode: what the tick has left, and never less than
-- MIN_STATEMENT_MS, so each poll gets on with a table that is being read.
local function pollLimit(): number
	return math.max(math.min(budgetMs() - used, sharedMs()), MIN_STATEMENT_MS)
end

local function pollTable(c, p, limit: number)
	p.loading = false
	if not c.alive then
		tables[c] = nil
		release("table", c)
		if p.mv ~= nil then
			table.insert(orphans, p.mv)
		end
		forget(c)
		return nil, 0, nil
	end
	if c.Table ~= c then
		c.Table = c
	end
	local mv = Database.storageOf(c)
	if p.mv ~= nil and p.mv ~= mv then
		table.insert(orphans, p.mv)
	end
	p.mv = mv
	if not mv then
		setField(c, "Ready", false)
		setField(c, "RowCount", 0)
		setError(c, "Storage isn't wired to a Map Var or SQL Table Storage brick")
		return "unwired", 0, nil
	end
	local info = Database.inspect(Database.storageFor(mv), false, limit)
	local err = info.error or ""
	-- every gate of a table that is to be compressed says why its queries fail
	if err == "" and not Database.hasPack() and Database.compressOf(c, mv) then
		err = "Compress needs the lib_pack mod, which isn't loaded"
	end
	setField(c, "Ready", info.status == "ok")
	setField(c, "RowCount", info.rows or 0)
	setError(c, err)
	p.loading = info.status == "loading"
	if p.loading and not p.listed then
		p.listed = true
		table.insert(loading, { c, p })
	end
	return string.format("%s %d %s %s", tostring(mv), info.version, info.status, info.error or ""),
		info.entries,
		info.version
end
Gates.pollTable = pollTable

local TOO_MANY_TABLES = "too many tables: %d SQL Table gates are wired\nand a SQL "
	.. "Database gate takes at most %d, so its queries fail"

-- What to say of a SQL Database gate's first foreign key that points at a table none of its
-- tables is, or nil. refs is a list of { table's name, the names its foreign keys point at },
-- and names has the lowercase names of the wired tables.
local function missingParent(refs, names): string?
	for _, r in refs do
		for _, parent in r[2] do
			if not names[string.lower(parent)] then
				return string.format(
					"%s references %s, but no wired table has that name",
					r[1],
					parent
				)
			end
		end
	end
	return nil
end

local function pollHub(c)
	if not c.alive then
		local h = hubs[c]
		hubs[c] = nil
		if h then
			release("hub", c)
		end
		forget(c)
		return
	end
	if c.Database ~= c then
		c.Database = c
	end
	local list = Database.tablesOf(c)
	local most = Database.limits.tables
	if #list > most then
		setField(c, "TableCount", 0)
		setError(c, string.format(TOO_MANY_TABLES, #list, most))
		return "many " .. #list
	end
	local ready, names, clash, refs = 0, {}, nil, {}
	-- the lowercase names of the tables that aren't ready, such as one still being read, and
	-- whether one was never read
	local others, unread = {}, false
	for _, t in list do
		local name = Database.tableName(t, true)
		if name then
			ready += 1
			local l = string.lower(name)
			if names[l] then
				clash = clash or "two tables are named " .. name .. "; queries use only the first"
			else
				local info = Database.inspect(Database.storageFor(Database.storageOf(t)), true)
				if info.references then
					table.insert(refs, { name, info.references })
				end
			end
			names[l] = true
		else
			local mv = Database.storageOf(t)
			local st = mv and Database.stateFor(Database.storageFor(mv))
			local other = st and (st.name or st.headName)
			if other then
				others[string.lower(other)] = true
			elseif st and st.refs == nil then
				unread = true
			end
		end
	end
	for l in others do
		names[l] = true
	end
	local missing = if unread then nil else missingParent(refs, names)
	local err = if clash and missing then clash .. "\n" .. missing else clash or missing or ""
	setField(c, "TableCount", ready)
	setError(c, err)
	return ready .. " " .. err
end

local function pollOne(c, p, limit: number)
	local ok, sig, entries, version = pcall(pollTable, c, p, limit)
	if not ok then
		log("table: " .. tostring(sig))
		p.wait = 1
		p.loading = false
	elseif sig == p.sig then
		local idle = math.min(IDLE_SECONDS + entries / IDLE_ENTRIES, LONGEST_SECONDS)
		p.wait = math.min(p.wait * 2, math.max(1, math.floor(idle / POLL_SECONDS)))
	else
		p.wait = 1
		-- the SQL Database gates show what their tables read
		wakeRound = round + 1
	end
	if ok then
		p.sig, p.version = sig, version
	end
	p.due = round + p.wait
end

-- After a run: the SQL Table gates it reached whose table changed since their last poll
-- (written, or read with someone else's change) poll in the next round. A SQL Database gate
-- with more tables than a database holds ran nothing.
function Gates.touched(job)
	local list
	if job.hub then
		list = Database.tablesOf(job.hub)
		if #list > Database.limits.tables then
			return
		end
	elseif job.tbl then
		list = { job.tbl }
	else
		return
	end
	for _, t in list do
		local p = tables[t]
		local mv = p and Database.storageOf(t)
		if mv and Database.stateFor(Database.storageFor(mv)).version ~= p.version then
			p.due = 0
		end
	end
	local h = job.hub and hubs[job.hub]
	if h then
		h.due = 0
	end
end

-- A SQL Table gate placed, or attached again (after a content reload, say): polled from
-- now, or held back past its owner's cap until the owner has room.
local function attachTable(c)
	local p = {
		due = 0,
		wait = 1,
		sig = nil,
		version = nil,
		mv = nil,
		loading = false,
		listed = false,
		owner = if Helpers.ownerOf then Helpers.ownerOf(c) else nil,
	}
	local t0 = os.clock()
	tables[c] = nil
	if place("table", c, p) then
		tables[c] = p
		if used < budgetMs() and sharedMs() > 0 then
			pollOne(c, p, pollLimit())
		else
			pcall(function()
				c.Table = c
			end)
		end
	end
	spend(t0, p.owner)
end
Gates.attachTable = attachTable

function Gates.isPolled(c): boolean
	return tables[c] ~= nil or hubs[c] ~= nil or triggers[c] ~= nil
end

-- Starts a round of polls every POLL_SECONDS, then polls its tables while the tick has
-- time; a round that doesn't fit goes on in the next ticks. The SQL Database gates come
-- after the tables, since they read what the tables last read.
local function polls()
	if pollAt > #pollList then
		local now = os.clock()
		if now - lastRound < POLL_SECONDS then
			return
		end
		lastRound = now
		round += 1
		pollList, pollAt = {}, 1
		for c, p in tables do
			if round >= p.due then
				table.insert(pollList, c)
			end
		end
		for h, rec in hubs do
			if round >= (rec.due or 0) or (rec.at or -1) < wakeRound then
				table.insert(pollList, h)
			end
		end
		for c, rec in triggers do
			if round >= rec.due or rec.at < wakeRound then
				table.insert(pollList, c)
			end
		end
	end
	local polled = false
	while
		pollAt <= #pollList and ((used < budgetMs() and sharedMs() > 0) or (starved and not polled))
	do
		local c = pollList[pollAt]
		pollAt += 1
		local t0 = os.clock()
		local h, p, r = hubs[c], tables[c], triggers[c]
		if h then
			if not alive(c) or recount("hub", c, h) then
				local ok, sig = pcall(pollHub, c)
				if not ok then
					log("database: " .. tostring(sig))
					sig = nil
				end
				local wait = h.wait or 1
				h.wait = if sig ~= nil and sig == h.sig
					then math.min(wait * 2, math.floor(IDLE_SECONDS / POLL_SECONDS))
					else 1
				h.sig, h.at, h.due = sig, round, round + h.wait
			end
		elseif p then
			if not alive(c) or recount("table", c, p) then
				pollOne(c, p, pollLimit())
			end
		elseif r then
			if not alive(c) or recount("trigger", c, r) then
				Gates.pollTrigger(c, r)
			end
		end
		spend(t0, if h then h.owner elseif p then p.owner elseif r then r.owner else nil)
		polled = true
	end
	-- runs that fill every tick still leave one poll a tick
	starved = pollAt <= #pollList and not polled
end

-- Reads the tables being read further with what is left of the tick, oldest first, so a
-- large table is ready in a few ticks rather than a poll round each time. Not while runs
-- wait: a run that waits for a whole budget gets the next tick.
local function loads()
	if #loading == 0 or waiting() > 0 then
		return
	end
	local function current(e): boolean
		local p = e[2]
		if tables[e[1]] == p and p.loading then
			return true
		end
		p.listed = false
		return false
	end
	local n = 0
	for _, e in loading do
		if current(e) then
			n += 1
			loading[n] = e
		end
	end
	for i = #loading, n + 1, -1 do
		loading[i] = nil
	end
	for _, e in loading do
		if used >= budgetMs() or sharedMs() <= 0 then
			break
		end
		local t0 = os.clock()
		pollOne(e[1], e[2], pollLimit())
		spend(t0, e[2].owner)
	end
end

-- The gates held back past their owner's cap get a place when one of that owner's went, and
-- every HELD_SECONDS, as an owner and an owner's cap can change. A pass goes through the
-- held gates SWEEP_STEP a tick (admitting, the ones it has yet to look at), and bills each
-- to its owner.
local admitting, admitAt = nil, 1

local function admitHeld()
	if not admitting then
		if #held == 0 then
			return
		end
		local now = os.clock()
		if not heldFreed and now - heldAt < HELD_SECONDS then
			return
		end
		heldFreed, heldAt = false, now
		admitting, admitAt, held = held, 1, {}
	end
	local last = math.min(admitAt + SWEEP_STEP - 1, #admitting)
	for i = admitAt, last do
		local e = admitting[i]
		local kind, c, rec = e[1], e[2], e[3]
		local t0 = os.clock()
		if heldOf[c] ~= e then
			-- placed again or gone since
			continue
		elseif not alive(c) then
			heldOf[c] = nil
			forget(c)
		else
			if Helpers.ownerOf then
				rec.owner = Helpers.ownerOf(c)
			end
			if admit(kind, c, rec) then
				heldOf[c] = nil
				setError(c, "")
				if kind == "table" then
					rec.due = 0
					tables[c] = rec
				elseif kind == "trigger" then
					rec.due = 0
					Gates.addTrigger(c, rec)
				else
					hubs[c] = rec
				end
			else
				table.insert(held, e)
			end
		end
		spend(t0, rec.owner)
	end
	admitAt = last + 1
	if admitAt > #admitting then
		admitting = nil
	end
end

-- One tick's look for removed gates and at the held gates, as if a gate had gone and one of
-- the owner's had made room: how many gates each still has to look at.
function Gates.sweepStep(): (number, number)
	if not sweeping then
		detached = true
	end
	if not admitting then
		heldFreed = true
	end
	sweepGone()
	admitHeld()
	return (if sweeping then #sweeping - sweepAt + 1 else 0),
		(if admitting then #admitting - admitAt + 1 else 0)
end

-- SQL Trigger gates -------------------------------------------------------------------------

-- Each gate has a watcher in db_triggers.luau, which hands it an item for each statement that
-- changed rows of its table. It takes one item at a time: runs Statement for its rows, in one
-- transaction, and then fires Exec Out once for each event in it. The game passes on one
-- pulse of an output a tick, so a gate fires at most once a tick and its other changes wait.
--
-- A gate's record has its owner, its place in the polls (due, wait, sig, and at, as for the
-- other gates), watch, key and hub (what watch was last pointed at), items from head to
-- tail, groups (the events of the first item left to fire) with the next at, and problem,
-- failure, and lost, the parts of its Error, with problemAt and position, where in Statement
-- the first two are.
local NO_HUB = "Database isn't wired to a SQL Database gate"
local NO_TABLE = "Table is empty:\nwrite the name of the table to watch in it"
local LOST = "too many changes were waiting:\nthose of the newest %s were dropped"
-- gates with changes to go through, the one that waited longest first
local busy = {}
-- gates whose inputs or settings may have changed
local changedInputs = {}
-- ticks in a row in which the changes waited for a run that needs a whole tick
local heldBack = 0
local HELD_TICKS = 3
local changesFirst = false

local function part(): any
	return Database._triggers()
end

local CLOSING = { ['"'] = '"', ["`"] = "`", ["["] = "]" }

-- The column names in Columns, by their lowercase names, or nil for none. A name with a comma
-- or spaces around it can be in quotes, as in SQL.
local function columnList(text: string): { [string]: string }?
	local out = nil
	local i = 1
	while i <= #text do
		local open, first = string.match(text, "^%s*()(.?)", i)
		local closing = CLOSING[first]
		local close = closing and string.find(text, closing, open + 1, true)
		local comma, name
		if close then
			name = string.sub(text, open + 1, close - 1)
			comma = string.find(text, ",", close, true)
		else
			comma = string.find(text, ",", i, true)
			name = Helpers.trim(string.sub(text, i, (comma or 0) - 1))
		end
		if name ~= "" then
			out = out or {}
			out[string.lower(name)] = name
		end
		i = (comma or #text) + 1
	end
	return out
end
Gates.columnList = columnList

local function textOf(v): string
	return if type(v) == "string" then v else ""
end

-- What the gate's watcher is pointed at, as the gate has it now.
local function triggerInputs(c)
	local hub = c.Database
	if hub ~= nil and Database.typeName(hub) ~= "sql:database" then
		hub = nil
	end
	return hub,
		textOf(c.Table),
		c.OnInsert ~= false,
		c.OnUpdate ~= false,
		c.OnDelete ~= false,
		textOf(c.Columns)
end

local function sameKey(a, b): boolean
	for i = 1, 6 do
		if a[i] ~= b[i] then
			return false
		end
	end
	return true
end

-- Error: what is wrong with the gate's settings, then with its last change. Error Position is
-- that of the last change's, or else of what is wrong with Statement.
local function showTrigger(c, rec)
	local lines = {}
	setPosition(c, INFO.trigger, if rec.failure then rec.position else rec.problemAt)
	if rec.problem then
		table.insert(lines, rec.problem)
	end
	if rec.failure and rec.failure ~= rec.problem then
		table.insert(lines, rec.failure)
	end
	if rec.lost > 0 then
		local count = if rec.lost == 1 then "statement" else rec.lost .. " statements"
		table.insert(lines, string.format(LOST, count))
	end
	setError(c, table.concat(lines, "\n"))
end

local function wake(c, rec)
	if not rec.busy then
		rec.busy = true
		table.insert(busy, c)
	end
end

-- Drops the changes that wait for a trigger gate.
local function dropWaiting(rec)
	part().clear(rec.watch)
	rec.items, rec.head, rec.tail, rec.groups, rec.lost = {}, 1, 0, nil, 0
end

-- Forgets a trigger gate: it no longer listens, and what waited for it is dropped.
function Gates.dropTrigger(c)
	local rec = triggers[c]
	if rec then
		dropWaiting(rec)
		part().stop(rec.watch)
		triggers[c] = nil
		release("trigger", c)
	end
	changedInputs[c] = nil
end

-- How often a statement that ran out of time is read again, as the server may have been busy.
local SLOW_TRIES = 3

-- What the parameters of Statement stand for on a table with these columns, as bindings in
-- db_triggers.luau gives them, or nil and its error. A gate's record keeps the last answer, so
-- a statement is read again only when it, the columns, or the gates' time change, or with
-- again, when it ran out of time.
local function bindingsFor(rec, sql: string, names, again: boolean): (any, any)
	local seen = budgetMs() .. "\0" .. sql .. "\0" .. table.concat(names, "\0")
	local late = again and rec.slow and rec.slow < SLOW_TRIES
	if rec.checked ~= seen or late then
		if rec.checked ~= seen then
			rec.checked, rec.slow = seen, nil
		end
		local ok, binds = pcall(part().bindings, sql, names, budgetMs())
		rec.binds, rec.bindError = if ok then binds else nil, if ok then nil else binds
		rec.slow = if not ok
				and string.find(Database.errorText(binds), "ran longer than", 1, true)
			then (rec.slow or 0) + 1
			else nil
	end
	return rec.binds, rec.bindError
end

-- What is wrong with a gate's table, or with Statement for it, or nil. Leaves where in
-- Statement it is in problemAt. again is as in bindingsFor.
local function problemOf(c, rec, again: boolean): string?
	rec.problemAt = nil
	if rec.watch.problem then
		return rec.watch.problem
	end
	local sql, tbl = textOf(c.Statement), rec.watch.tbl
	if not tbl or not string.find(sql, "%S") then
		return nil
	end
	local names = {}
	for i, col in tbl.cols do
		names[i] = col.name
	end
	local binds, err = bindingsFor(rec, sql, names, again)
	if binds then
		return nil
	end
	rec.problemAt = charsBefore(sql, Database.errorPosition(err))
	return Database.errorText(err)
end

-- Reads a trigger gate's inputs, looks for its table, and shows what is wrong. The gate
-- polls less and less often while nothing changes, as the others do; a table made, dropped,
-- or renamed by SQL finds its watchers at once.
local function readTrigger(c, rec)
	local key = { triggerInputs(c) }
	local hub, name = key[1], key[2]
	local w, why = rec.watch, nil
	local moved = rec.key and (rec.key[1] ~= hub or rec.key[2] ~= name)
	local off = not (key[3] or key[4] or key[5])
	if moved or (off and rec.head <= rec.tail) then
		-- what waits is of another table, or the gate was stopped
		dropWaiting(rec)
		rec.shown = false
	end
	if rec.failure and (moved or rec.failed ~= textOf(c.Statement)) then
		-- the failure of a statement that is no longer there, or on another table
		rec.failure, rec.shown = nil, false
	end
	local was = rec.problemAt
	rec.problemAt = nil
	if not hub or not string.find(name, "%S") then
		part().aim(w, nil, "", {}, nil)
		why = if hub then NO_TABLE else NO_HUB
	else
		local db = Database.attach(hub)
		if w.db ~= db or not (rec.key and sameKey(rec.key, key)) then
			rec.hub = hub
			part().aim(
				w,
				db,
				name,
				{ insert = key[3] or nil, update = key[4] or nil, delete = key[5] or nil },
				columnList(key[6])
			)
		else
			part().check(w)
		end
		why = problemOf(c, rec, true)
	end
	rec.key = key
	if why ~= rec.problem or was ~= rec.problemAt or not rec.shown then
		rec.problem, rec.shown = why, true
		showTrigger(c, rec)
	end
	return (why or "") .. tostring(w.tbl)
end

function Gates.pollTrigger(c, rec)
	if not alive(c) then
		Gates.dropTrigger(c)
		forget(c)
		return
	end
	local ok, sig = pcall(readTrigger, c, rec)
	if not ok then
		log("trigger: " .. Database.errorText(sig))
		sig = nil
	end
	rec.wait = if sig ~= nil and sig == rec.sig
		then math.min(rec.wait * 2, math.floor(IDLE_SECONDS / POLL_SECONDS))
		else 1
	rec.sig, rec.at, rec.due = sig, round, round + rec.wait
end

-- Gives the record of a trigger gate that its owner has room for a watcher, and starts it anew,
-- as it may have had one before.
function Gates.addTrigger(c, rec)
	rec.items, rec.head, rec.tail, rec.groups, rec.lost = {}, 1, 0, nil, 0
	rec.busy, rec.shown, rec.key, rec.hub, rec.sql, rec.sig = false, false, nil, nil, nil, nil
	rec.problem, rec.problemAt, rec.failure, rec.wait = nil, nil, nil, 1
	setField(c, "Failed", false)
	rec.watch = part().watcher({
		push = function(item)
			item.hub = rec.hub
			rec.tail += 1
			rec.items[rec.tail] = item
			wake(c, rec)
		end,
		onLost = function()
			rec.lost += 1
			wake(c, rec)
		end,
	})
	triggers[c] = rec
end

-- A SQL Trigger gate placed, or attached again: it listens from now, or once its owner has room.
local function attachTrigger(c)
	local t0 = os.clock()
	Gates.dropTrigger(c)
	local rec = {
		owner = if Helpers.ownerOf then Helpers.ownerOf(c) else nil,
		due = 0,
		wait = 1,
		at = -1,
	}
	if place("trigger", c, rec) then
		Gates.addTrigger(c, rec)
		Gates.pollTrigger(c, rec)
	end
	spend(t0, rec.owner)
end
Gates.attachTrigger = attachTrigger

-- Runs Statement for each row of an item in one transaction, and leaves what went wrong and
-- where in the item. Returns whether to try again on a fresh tick, as runJob does for a query
-- gate's run.
local function runStatement(c, rec, item, limit: number): boolean
	local sql = textOf(c.Statement)
	rec.failed = sql
	-- whether an error of a run with the time ms is worth another try
	local function retry(err: string, ms: number): boolean
		if
			item.retried
			or not string.find(err, "^query too large")
			or (ms >= budgetMs() and not string.find(err, "ran longer than", 1, true))
		then
			return false
		end
		item.retried = true
		return true
	end
	if string.find(sql, "%S") then
		local T = part()
		local binds, wrong = bindingsFor(rec, sql, item.names, true)
		if not binds then
			item.failure = Database.errorText(wrong)
			item.position = charsBefore(sql, Database.errorPosition(wrong))
			return retry(item.failure, budgetMs())
		else
			local changes = item.changes
			local db, why = Database.attach(item.hub)
			local done, err, at, run = false, why, nil, 0
			if db then
				done, err, at, run = db:_each(sql, #changes, function(i)
					return T.paramsFor(binds, changes[i])
				end, { maxTime = limit, oneStatement = true })
				pcall(Gates.touched, { hub = item.hub })
			end
			if not done then
				if retry(err, limit) then
					return true
				end
				if #changes > 1 then
					err ..= string.format(
						"\n(at row %d of %d; Statement changed nothing for any of them)",
						run,
						#changes
					)
				end
				item.failure, item.position = err, charsBefore(sql, at)
			end
		end
	end
	return false
end

-- One step of a trigger gate with changes to go through: runs Statement for its next item, if
-- it has none left to fire, and fires once. Items past number upTo wait. Returns whether it has
-- more to do.
local function stepTrigger(c, rec, limit: number, upTo: number): boolean
	local item = rec.items[rec.head]
	if not item then
		showTrigger(c, rec)
		rec.lost = 0
		return false
	elseif item.seq > upTo then
		return true
	end
	if not rec.groups then
		item.failure, item.position = nil, nil
		if runStatement(c, rec, item, if item.retried then budgetMs() else limit) then
			return true
		end
		rec.groups, rec.next = part().groups(item.changes), 1
	end
	local list = rec.groups[rec.next]
	rec.next += 1
	if rec.next > #rec.groups then
		rec.groups = nil
		rec.items[rec.head] = nil
		rec.head += 1
		part().release(rec.watch, item)
		if rec.head > rec.tail then
			rec.items, rec.head, rec.tail = {}, 1, 0
		end
	end
	local first = list[1]
	setField(c, "Event", first[2])
	setField(c, "Rows", #list)
	setField(c, "RowId", first[3])
	rec.failure, rec.position = item.failure, item.position
	setField(c, "Failed", rec.failure ~= nil)
	-- as of now: the table may have come or gone since the last poll
	if rec.watch.db then
		rec.problem = problemOf(c, rec, false)
	end
	showTrigger(c, rec)
	if not rec.items[rec.head] then
		-- shown with this change, and no longer with the next
		rec.lost = 0
	end
	c.ExecOut = true
	return rec.items[rec.head] ~= nil
end

-- The gates of a list with one of each owner in turn, so that an owner's slow gates hold up
-- nobody else's. Each owner's gates stay in their order.
local function inTurns(list)
	local owners, of = {}, {}
	for _, c in list do
		local owner = triggers[c] and triggers[c].owner or -1
		local mine = of[owner]
		if not mine then
			mine = {}
			of[owner] = mine
			table.insert(owners, mine)
		end
		table.insert(mine, c)
	end
	if #owners < 2 then
		return list
	end
	local out, i = table.create(#list), 1
	while #out < #list do
		for _, mine in owners do
			if mine[i] then
				table.insert(out, mine[i])
			end
		end
		i += 1
	end
	return out
end
Gates.inTurns = inTurns

-- Goes through the changes up to number upTo: the callbacks of table:onChange, then each trigger
-- gate with some, one step each, until the tick's budget is used, or half of it when runs
-- wait. A run that waits for a whole tick goes first, for a few ticks.
local function changes(upTo: number)
	local T = part()
	local callbacks = T.waiting()
	if not callbacks and #busy == 0 then
		heldBack = 0
		return
	end
	local job = queue[head]
	if job and job.retried and not ended(job) and heldBack < HELD_TICKS then
		heldBack += 1
		return
	end
	heldBack = 0
	local most = if waiting() > 0 then budgetMs() / 2 else budgetMs()
	if callbacks then
		local t0 = os.clock()
		local left = math.min(most - used, sharedMs())
		T.fire(math.max(if #busy > 0 then left / 2 else left, 0), upTo)
		spend(t0)
	end
	local list, seen = inTurns(busy), {}
	busy = {}
	local stepped = false
	for i, c in list do
		local rec = triggers[c]
		-- a gate attached again can be in the list twice
		if not rec or not rec.busy or seen[c] then
			continue
		elseif stepped and (used >= most or sharedMs() <= 0) then
			-- the ones that didn't get a step come first on the next tick
			table.move(busy, 1, #busy, #list - i + 2)
			table.move(list, i, #list, 1, busy)
			break
		end
		if not alive(c) then
			Gates.dropTrigger(c)
			continue
		end
		local t0 = os.clock()
		local left = math.max(math.min(budgetMs() - used, sharedMs()), MIN_STATEMENT_MS)
		local ok, more = pcall(stepTrigger, c, rec, left, upTo)
		if not ok then
			log("trigger: " .. Database.errorText(more))
			more = rec.items[rec.head] ~= nil
		end
		seen[c] = true
		rec.busy = more
		if more then
			table.insert(busy, c)
		end
		spend(t0, rec.owner)
		stepped = true
	end
end

-- Reads the trigger gates again whose inputs or settings changed, while the tick has time.
local function readChanged()
	for c in changedInputs do
		if used >= budgetMs() then
			break
		end
		changedInputs[c] = nil
		local rec = triggers[c]
		if rec and alive(c) then
			local t0 = os.clock()
			local ok, key = pcall(function()
				return { triggerInputs(c) }
			end)
			local sql = ok and textOf(c.Statement)
			if ok and not (rec.key and sameKey(rec.key, key) and rec.sql == sql) then
				rec.sql = sql
				Gates.pollTrigger(c, rec)
			end
			spend(t0, rec.owner)
		end
	end
end

-- How many SQL Table, SQL Database, and SQL Trigger gates are polled, Map Vars wait to be
-- forgotten and tables are being read.
local function cached()
	return {
		tableGates = Helpers.count(tables),
		databaseGates = Helpers.count(hubs),
		triggerGates = Helpers.count(triggers),
		heldGates = #held + (if admitting then #admitting - admitAt + 1 else 0),
		orphans = #orphans,
		loading = #loading,
	}
end

local function tick()
	rollover()
	deferred = false
	-- Lua transactions opened with BEGIN that went too long without a statement end here
	pcall(Database._expireIdle)
	-- what changes from here on fires on the next tick
	local T = part()
	local upTo = T.last()
	sweepGone()
	admitHeld()
	forgetOrphans()
	readChanged()
	-- the changes come before the runs on every other tick, so that neither keeps the other
	-- from the budget
	local first = changesFirst
	changesFirst = not first
	if first then
		changes(upTo)
	end
	if starved then
		polls()
		drain()
	else
		drain()
		polls()
	end
	if not first then
		changes(upTo)
	end
	T.checkAll(0.5)
	loads()
	if share and waiting() == 0 and pollAt > #pollList and #loading == 0 and #busy == 0 then
		share:release()
	end
end

function Gates.start(helpers)
	Helpers = helpers
	Database.setGateCounts(cached)
	log = Helpers.logger()
	ticker = Helpers.ticker(tick)
	share = if Helpers.share
		then Helpers.share("sql:work", {
			seconds = function()
				return budgetMs() / 1000
			end,
		})
		else nil
	local run, specs = {}, {}
	for _, g in Specs do
		if g.exec then
			assert(GATES[g.id], "no run for gate " .. g.id)
			run[g.id] = queued(g.id)
			table.insert(specs, g)
		elseif g.id == "quote_name" then
			run[g.id] = quoteNameGate
			table.insert(specs, g)
		end
	end
	kit = Helpers.gates({
		mod = "sql",
		specs = specs,
		run = run,
		message = Database.errorText,
		-- a failed run never empties a Map Var that holds a table
		keepVar = Database.isTableStorage,
		-- every run waits in the queue as a deferred run, so the per-owner cap is the
		-- server's one for waiting gates
		maxOwnerRunning = function()
			return Helpers.setting("ownerWaiting")
		end,
		ownerRunningMessage = "This owner has too many SQL gates waiting for database time",
	})
	kit:start()
	ticker:start()
	local TableType = assert(Content.Component.Get("sql:table"))
	local HubType = assert(Content.Component.Get("sql:database"))
	local TriggerType = assert(Content.Component.Get("sql:trigger"))
	local QuoteType = assert(Content.Component.Get("sql:quote_name"))
	local StoreType = assert(Content.Component.Get("sql:table_storage"))
	-- a placed or loaded SQL Table gate reads its Map Var at once when the tick has time
	-- left, and otherwise on the next round of polls
	TableType.Attached:Observe(function(ev)
		ticker:ensure()
		wakeRound = round + 1
		local c = ev.component
		if c and c.alive then
			attachTable(c)
		end
	end)
	TableType.Detached:Observe(function()
		ticker:ensure()
		detached = true
		wakeRound = round + 1
	end)
	HubType.Attached:Observe(function(ev)
		ticker:ensure()
		local c = ev.component
		if c and c.alive then
			local h = { owner = if Helpers.ownerOf then Helpers.ownerOf(c) else nil }
			local t0 = os.clock()
			hubs[c] = nil
			if place("hub", c, h) then
				hubs[c] = h
				pcall(pollHub, c)
			end
			spend(t0, h.owner)
		end
	end)
	HubType.Detached:Observe(function()
		ticker:ensure()
		detached = true
	end)
	-- the trigger gates of an earlier run of this file listen no more; each attaches again
	part().dropPushers()
	TriggerType.Attached:Observe(function(ev)
		ticker:ensure()
		local c = ev.component
		if c and c.alive then
			attachTrigger(c)
		end
	end)
	TriggerType.Detached:Observe(function()
		ticker:ensure()
		detached = true
	end)
	-- a wired input changed (Execute), or a script or the settings wrote one (Changed)
	local function changed(ev)
		local c = ev.component
		if triggers[c] then
			changedInputs[c] = true
		end
	end
	TriggerType.Execute:Observe(changed)
	TriggerType.Changed:Observe(changed)
	-- a placed or loaded SQL Table Storage brick offers itself on its Storage output
	StoreType.Attached:Observe(function(ev)
		local c = ev.component
		if c and c.alive then
			pcall(function()
				c.Storage = c
			end)
		end
	end)
	-- a placed or loaded SQL Quote Name shows its output at once
	QuoteType.Attached:Observe(function(ev)
		if ev.component and ev.component.alive then
			pcall(kit.runGate, kit, ev.component, "quote_name")
		end
	end)
end

-- Runs gate id on component c as a pulse to its Exec would.
function Gates.runGate(c, id: string)
	return kit:runGate(c, id)
end

-- Asset and component ids of every gate.
function Gates.ids(): ({ string }, { string })
	local bricks, components = {}, {}
	for _, g in Specs do
		table.insert(bricks, "sql:" .. g.id .. "_gate")
		table.insert(components, "sql:" .. g.id)
	end
	return bricks, components
end

return Gates
