--!nonstrict
-- A small SQL database whose tables live in storages (see db_storage.luau), such as Map Vars.
-- Plain Luau with no game API. Other mods get it through sql's Lua API (api.luau); REGEXP
-- uses regex (Database.setRegex), the JSON functions json (Database.setJson), compressed
-- pages and compress() lib_pack (Database.setPack), the date and time functions
-- lib_datetime (Database.setDatetime), and uuid(), uuid7(), and ulid() lib_id
-- (Database.setId).
--
--   local db = Database.new({ slots = function() return { { storage = s, name = "scores" } } end })
--   local res =
--     db:exec("INSERT INTO scores (player, points) VALUES (?, ?)", { "ExamplePlayer", 10 })
--   for _, r in db:query("SELECT player, points FROM scores WHERE points > ?", { 5 }) do ... end
--
-- A storage holds one table as integer keys and string values (the "db1" format):
--   key 0   the header: "db1 <name> <writes>", then "col ..." , "unique ..." and "index ..." lines
--           (and "pk ..." with the columns of a primary key that isn't the row id)
--   key 1.. pages of rows, one row per line: "<rowid>,<value>,<value>..."
-- A table whose pages are compressed has the tag "db2" instead, and each of its pages is
-- either as above or "~z" and the page's text as zlib data in Z85. "db3" and "db4" are the
-- same with an AUTOINCREMENT row id. A table with CHECK constraints has the tag "db5", then
-- the line "needs ..." with what it uses of those ("packed" and "seq") and "check", and a
-- "check <column number or 0> <text> [<name>]" line for each constraint. So has one with
-- foreign keys, with "fkey" in its needs line and an "fkey ..." line for each (see
-- Tbl:schemaLines in db_storage.luau).
-- Values are tagged: i42, r1.5, sText (escaped), n (NULL), b1 / b0, v<x>;<y>;<z>, c<r>;<g>;<b>;<a>.
-- In text, %, comma, space (header only) and control characters are written as %XX.
--
-- Typing follows SQLite STRICT tables: a value that can't be converted to its column's type
-- without loss is an error. INTEGER values are Luau integers, REAL values numbers.
--
-- This file holds the limits, NULL, and the databases (DB, Handle, new, open, and inspect),
-- and builds the db_* parts into one instance that the functions below forward to:
-- db_values (values, conversion, encoding, and statement clocks), db_parser, db_storage
-- (storages and table state), db_functions (arithmetic, LIKE and GLOB, the scalar functions,
-- and REGEXP), db_json, db_dates (date and time functions), db_extras (ids and
-- compression), db_compile (aggregates and expressions), db_triggers (who listens to which
-- table, and what changed), db_keys (foreign keys), db_exec (planning, INSERT, UPDATE, DELETE,
-- and SELECT), and db_schema (CREATE, DROP, and ALTER). A reload of any part rebuilds them all;
-- a database made before it keeps the code it was made with. db_stamp tells this file when a
-- part has loaded again.

local Helpers = require("@lib_helpers/server/api")
local Stamp = require("./db_stamp")
local Values = require("./db_values")
local Parser = require("./db_parser")
local Storage = require("./db_storage")
local Functions = require("./db_functions")
local JsonFunctions = require("./db_json")
local Dates = require("./db_dates")
local Extras = require("./db_extras")
local Compile = require("./db_compile")
local Triggers = require("./db_triggers")
local Keys = require("./db_keys")
local Exec = require("./db_exec")
local Schema = require("./db_schema")

local Database = {}

-- NULL keeps one identity across content reloads, so the NULLs other mods hold still equal
-- the one the engine makes. A reload of sql while a loaded mod depends on it runs every sql
-- module again, so NULL is kept outside them, with Helpers.keep: lib_helpers holds it and
-- gives the same one again for the same key. NULL and its metatable are frozen from the
-- start, so it stays the same whether or not the game freezes it for a mod, and
-- Helpers.freeze passes it through instead of making a view of it.
local NULL = Helpers.keep("sql:null", function()
	return table.freeze(setmetatable(
		{},
		table.freeze({
			__tostring = function()
				return "NULL"
			end,
		})
	))
end)
Database.NULL = NULL

-- The transactions opened with BEGIN or SAVEPOINT that haven't ended, of every build: a
-- build rolls back the ones made before it, so that a content reload of sql ends them. Kept
-- with Helpers.keep, as NULL is, so that a reload that runs this module again finds them.
local RELOADED = "the transaction was rolled back: sql was reloaded"
local OPEN = Helpers.keep("sql:openTransactions", function()
	return {}
end)

-- Who listens to which table, kept the same way, so that a reload loses no listener of a mod
-- that is still there.
local TRIGGER_STATE = Helpers.keep("sql:triggers", Triggers.state)

local PAGE_LIMIT = 32700 -- a page never holds more (a stored string keeps 32,768 bytes)
local MAX_ROWID = 9007199254740991

Database.defaults = {
	maxScan = 50000, -- rows visited per statement
	maxResult = 10000, -- result rows per statement
	maxResultBytes = 1024 * 1024, -- bytes of text in a statement's result rows
	maxWrite = 50000, -- rows a statement may change
	maxTime = 5000, -- milliseconds a statement may run, reading its tables included
	maxReadTime = 4, -- milliseconds a read outside a statement decodes before it stops
	maxLikeSteps = 10000000, -- LIKE and GLOB matching steps per statement
	maxRegexSteps = 200000, -- regex steps per statement, all rows together (10 to 15 ms)
	timeZone = "UTC", -- the zone of the localtime and utc date modifiers (lib_datetime's names)
	-- milliseconds a transaction opened with BEGIN or SAVEPOINT may go without a statement
	-- before it rolls back
	maxIdleTime = 10000,
}

-- What one statement and one table may hold, so that no statement, parameter or Map Var
-- can make one step of the engine slow. Each fails with an error that names it.
local LIMITS = {
	sources = 8, -- tables in one FROM, joins included
	conjuncts = 64, -- AND terms in one WHERE or ON
	columns = 64, -- columns of a table
	indexes = 8, -- indexes of a table: UNIQUE and PRIMARY KEY constraints and CREATE INDEX
	foreignKeys = 8, -- foreign keys of a table, whose own indexes don't count as indexes
	args = 127, -- arguments of one function call
	argBytes = 256 * 1024, -- bytes of text the arguments of one function call hold together
	nodes = 32768, -- terms and operators of one statement
	depth = 1000, -- levels of one expression's tree; 1 + 1 + ... + 1 has one per +
	subqueries = 32, -- levels of SELECT nested inside one statement's expressions and FROM
	compound = 500, -- SELECTs of one compound select, as in SQLite
	terms = 2000, -- terms of one ORDER BY or GROUP BY, as in SQLite
	statements = 10000, -- statements of one call of db:exec, db:query, db:try, or db:run
	transactions = 32, -- levels of db:transaction, one inside the next
	tables = 32, -- tables of one database (SQL Table gates of one SQL Database gate)
}
Database.limits = table.freeze(LIMITS)

-- Regex steps a statement gets per millisecond of its time limit, so its regex work fits
-- inside it (regex runs about 14,000 to 16,000 steps per millisecond).
local REGEX_STEPS_PER_MS = 12000

local MAX_TEXT = 32768 -- the most bytes a text result keeps (a game string field keeps as many)
-- What one storage may hold. A read of a bigger one stops before decoding it, with
-- "table too large", so a crafted Map Var can't make each read of it slow; writes that
-- would pass these fail the same way.
local MAX_TABLE_ROWS = 50000
local MAX_TABLE_BYTES = 4 * 1024 * 1024 -- the header and every page together
local MAX_TABLE_PAGES = 4096
Database.tableLimits = { rows = MAX_TABLE_ROWS, bytes = MAX_TABLE_BYTES, pages = MAX_TABLE_PAGES }

local function fail(msg: string, ...)
	error({ dbError = string.format(msg, ...) }, 0)
end

-- As fail, for an error with a place in the SQL text: at is the byte it is at, from 1, in the
-- statement being parsed or run. DB:run makes it the place in the whole text it was given. A
-- node or name the engine made itself has none (nil or 0).
local function failAt(at: number?, msg: string, ...)
	error({
		dbError = string.format(msg, ...),
		position = if at and at > 0 then at else nil,
	}, 0)
end

local function errText(e): string
	if type(e) == "table" and e.dbError then
		return e.dbError
	end
	return tostring(e)
end
Database.errorText = errText

-- Where in the SQL text an error raised by db:run is, as a byte index from 1, or nil.
local function errPosition(e): number?
	return if type(e) == "table" then e.position else nil
end
Database.errorPosition = errPosition

-- regex's, json's, lib_pack's, lib_datetime's, and lib_id's APIs (Database.setRegex,
-- setJson, setPack, setDatetime, and setId) and the value makers (Database.setValueMakers),
-- which each build gets
local regexApi, jsonApi, packApi, datetimeApi, idApi = nil, nil, nil, nil, nil
local vectorMaker, colorMaker = nil, nil
-- how callbacks run (Database._setTasks)
local tasksApi = nil

-- The instance's own part, made after the others: the databases.
local function makeDatabases(P)
	local NULL, run = P.NULL, P.run
	local V = P.values
	local compare, decodeValue, encodeValue, fromLua =
		V.compare, V.decodeValue, V.encodeValue, V.fromLua
	local I0, kindOf, newClock, setValueMakers = V.I0, V.kindOf, V.newClock, V.setValueMakers
	local overTime = V.overTime
	local textOf = V.textOf
	local parse = P.parser.parse
	local St = P.storage
	local mapStorage, memoryStorage, newState, STATE_FIELD =
		St.mapStorage, St.memoryStorage, St.newState, St.STATE_FIELD
	local pageStorage = St.pageStorage
	local STATES = St.STATES
	local setRegex = P.functions.setRegex
	local setJson = P.json.setJson
	local E = P.exec
	local commit, rollback, runDelete, runInsert = E.commit, E.rollback, E.runDelete, E.runInsert
	local runSelect, runUpdate = E.runSelect, E.runUpdate
	local endTransaction, joinLevel, keep, undoLevel =
		E.endTransaction, E.joinLevel, E.keep, E.undoLevel
	local isConstraintError, NEEDS_REGEX = E.isConstraintError, E.NEEDS_REGEX
	local finishKeys = P.keys.finish
	local Tr = P.triggers
	local split = P.parser.split
	local Sc = P.schema
	local runAlter, runCreateIndex, runCreateTable, runDropIndex =
		Sc.runAlter, Sc.runCreateIndex, Sc.runCreateTable, Sc.runDropIndex
	local runDropTable = Sc.runDropTable

	------------------------------------------------------------------------------
	-- Databases

	local DB = {}
	DB.__index = DB

	-- provider: { slots = function() -> { { storage, name? } }, create = function(name) -> slot? }
	-- and for a database of one table, around = function() -> { { storage } }, the storages of
	-- each database its storage is part of, where its foreign keys find other tables. With
	-- it, keyless = function(states) -> whether none of those has a foreign key, or false when
	-- it can't tell; states has the table states by storage key.
	local function new(provider, options)
		return setmetatable({
			provider = provider,
			options = options or {},
			lastInsertId = I0,
			byName = {},
			missing = {},
			missingCount = 0,
			-- where the running statement finds tables for foreign keys (see DB:keyLists)
			lists = false,
			-- the open transaction's innermost level, false when none (see DB:transaction and
			-- the transaction statements)
			tx = false,
			-- why a transaction opened with BEGIN or SAVEPOINT ended by itself, for the next
			-- statement to raise
			txEnded = false,
			list = {},
		}, DB)
	end

	-- A database of tables kept in memory; CREATE TABLE makes a storage.
	local function memory(options)
		local slots = {}
		return new({
			slots = function()
				return slots
			end,
			create = function(name)
				local slot = { storage = memoryStorage(), name = name }
				table.insert(slots, slot)
				return slot
			end,
		}, options)
	end

	-- A database of one table in one storage: a storage, or a Map Var. While it is empty,
	-- CREATE TABLE of any name (or of spec.name, when given) fills it.
	local function open(spec, options)
		local storage = spec.storage
		-- a storage is a Lua table; anything else (a Map Var component) gets one made over it
		if storage ~= nil and type(storage) ~= "table" then
			storage = mapStorage(storage)
		end
		local slots = {
			{
				storage = storage,
				name = spec.name,
				any = spec.name == nil,
				compress = spec.compress,
			},
		}
		return new({
			slots = function()
				return slots
			end,
			around = spec.around,
			keyless = spec.keyless,
		}, options)
	end

	local function stateFor(storage)
		local key = storage.key or storage
		local own = type(key) == "table"
		local st = if own then rawget(key, STATE_FIELD) or STATES[key] else STATES[key]
		if not st then
			st = newState(storage)
			if not (own and pcall(rawset, key, STATE_FIELD, st)) then
				STATES[key] = st
			end
		end
		st.storage = storage
		return st
	end

	-- Drops what was read from the storage with this key (a Map Var, say, once it is gone).
	local function forget(key)
		STATES[key] = nil
		Tr.dropBox(key)
		if type(key) == "table" then
			pcall(rawset, key, STATE_FIELD, nil)
		end
	end

	-- How many storage keys that aren't Lua tables (Map Vars) have a read state.
	local function stateCount(): number
		return Helpers.count(STATES)
	end

	-- Drops the read state of every storage key for which gone(key) is true.
	local function sweep(gone)
		for key in STATES do
			if gone(key) then
				STATES[key] = nil
				Tr.dropBox(key, true)
			end
		end
	end

	-- How long a name that no table has is remembered, so that statements on it don't read every
	-- table each time, and how many such names are kept.
	DB.MISSING_SECONDS, DB.MISSING_NAMES = 0.2, 64
	DB.TOO_MANY_TABLES = "too many tables: a database holds at most %d"

	function DB:refresh()
		self.lists = false
		local slots = self.provider.slots()
		if #slots > LIMITS.tables then
			fail(DB.TOO_MANY_TABLES, LIMITS.tables)
		end
		-- the list is made anew only when its states change
		local old = self.list
		local changed = #slots ~= #old
		local list = nil
		for i, slot in slots do
			local st = stateFor(slot.storage)
			st.slotName, st.anyName = slot.name, slot.any
			-- true or false: the form the table's pages are written in from its next write on;
			-- without lib_pack, a statement on a table that asks for compression fails (see
			-- findTable), and the other tables still answer
			local compress = slot.compress
			st.wantPack = if compress == nil then nil else compress == true
			if not list and (changed or old[i] ~= st) then
				changed = true
				list = table.move(old, 1, i - 1, 1, table.create(#slots))
			end
			if list then
				list[i] = st
			end
		end
		if changed then
			self.list = list or {}
			self:forgetNames()
		end
	end

	-- Every database forgets the names it found missing when any of them makes or drops a table,
	-- as two databases can share storages.
	DB.namesVersion = 0
	-- a table was read that has another name than before
	function P.nameRead()
		DB.namesVersion += 1
	end

	function DB:forgetNames()
		DB.namesVersion += 1
		self.byName, self.missing, self.missingCount, self.missingVersion =
			{}, {}, 0, DB.namesVersion
	end

	function DB:allTables()
		local out = {}
		for _, st in self.list do
			st:sync()
			if st:usable() then
				table.insert(out, st)
			end
		end
		return out
	end

	-- A table an open transaction has changed: only that transaction's database may use it
	-- until the transaction ends.
	local expireIdle

	local function checkLock(self, st)
		local owner = st.lockedBy
		if owner ~= self then
			local tx = owner and owner.tx
			if not (tx and expireIdle(tx.root)) then
				fail(
					"database is locked:\na transaction that hasn't committed yet has changed "
						.. "table %s",
					st.name or (tx and tx.root.names[st]) or "?"
				)
			end
			st:sync()
			return
		end
		local tx = self.tx
		if tx and st.version ~= tx.root.versions[st] then
			E.changedOutside(tx.root, st)
		end
	end

	-- A table found by name, for a statement: one whose slot asks for compression needs
	-- lib_pack.
	local function found(st)
		if st.wantPack and not packApi then
			fail("compressed pages need the lib_pack mod, which isn't loaded")
		end
		return st
	end

	function DB:findTable(name: string)
		if self.missingVersion ~= DB.namesVersion then
			self.byName, self.missing, self.missingCount, self.missingVersion =
				{}, {}, 0, DB.namesVersion
		end
		-- byName's keys are lowercase, so a name found as it is needs no string.lower
		local lname = name
		local st = self.byName[name]
		if not st then
			lname = string.lower(name)
			st = self.byName[lname]
		end
		if st then
			st:sync()
			if st:named() and (st.name == name or string.lower(st.name) == lname) then
				if st.lockedBy then
					checkLock(self, st)
				end
				return if st:usable() then found(st) else nil
			end
		end
		local missing = self.missing[lname]
		if missing and os.clock() < missing then
			return nil
		end
		local map = {}
		for _, s in self.list do
			s:sync()
			if s:named() then
				local n = string.lower(s.name)
				if not map[n] then
					map[n] = s
				end
			end
		end
		self.byName = map
		local st2 = map[lname]
		if not st2 then
			for _, s in self.list do
				if s.status == "bad" and s.badName and string.lower(s.badName) == lname then
					fail("%s", s.error)
				end
			end
			if self.missingCount >= DB.MISSING_NAMES then
				self.missing, self.missingCount = {}, 0
			end
			self.missing[lname] = os.clock() + DB.MISSING_SECONDS
			self.missingCount += 1
			return nil
		end
		if st2.lockedBy then
			checkLock(self, st2)
		end
		return if st2:usable() then found(st2) else nil
	end

	-- The lists of tables foreign keys are looked up in, for the running statement: the
	-- database's own, or for a database of one table in a storage the game holds, those of the
	-- SQL Database gates the table is wired to.
	function DB:keyLists()
		local lists = self.lists
		if not lists then
			local around = self.provider.around
			if around then
				lists = around()
				for _, list in lists do
					for i, storage in list do
						list[i] = stateFor(storage)
					end
				end
			else
				lists = { self.list }
			end
			self.lists = lists
		end
		return lists
	end

	-- Reads a table that a statement on another one needs for a foreign key; one that can't be
	-- read fails, by its name and why it is needed.
	function DB:readFor(st, why: string)
		st:sync()
		if st.lockedBy then
			checkLock(self, st)
		end
		local name = st.name or st.headName or "?"
		if st.status == "loading" then
			fail(
				"query too large: it ran longer than %s ms,\nand was still reading table %s, %s",
				string.format("%g", if run.clock then run.clock.ms else 0),
				name,
				why
			)
		elseif st.status == "bad" then
			fail("can't read table %s, %s:\n%s", name, why, st.error or "?")
		end
	end

	function DB:emptySlot(name: string)
		local lname = string.lower(name)
		for _, s in self.list do
			s:sync()
			if
				s.status == "empty"
				and (s.anyName or (s.slotName and string.lower(s.slotName) == lname))
			then
				return s
			end
		end
		if self.provider.create then
			if #self.list >= LIMITS.tables then
				fail(DB.TOO_MANY_TABLES, LIMITS.tables)
			end
			local slot = self.provider.create(name)
			if slot then
				local s = stateFor(slot.storage)
				s.slotName = slot.name
				table.insert(self.list, s)
				s:sync()
				return s
			end
		end
		return nil
	end

	local RUN = {
		select = runSelect,
		insert = runInsert,
		update = runUpdate,
		delete = runDelete,
	}

	local NO_OPTS = table.freeze({})

	-- Counts a statement's result rows and text against what the results of its call may hold
	-- together (calls), before its changes are kept.
	local function chargeCall(calls, data)
		local rows = calls.rows + #data
		if rows > calls.maxRows then
			fail("query too large: the results of one call hold more than %d rows", calls.maxRows)
		end
		local bytes = calls.bytes
		for _, vals in data do
			for _, v in vals do
				if type(v) == "string" then
					bytes += #v
				end
			end
		end
		if bytes > calls.maxBytes then
			fail(
				"query too large: the results of one call hold more than %d bytes of text",
				calls.maxBytes
			)
		end
		calls.rows, calls.bytes = rows, bytes
	end

	-- Finds the table st changes, into ctx.target, and runs fn(self, st, ctx, res, tx), with a
	-- regex budget when only that table's CHECK constraints use regex: a statement that uses it
	-- has one already (ctx.regexOpen).
	local function onTarget(fn, self, st, ctx, res, tx)
		local tbl = self:findTable(st.table)
		ctx.target = tbl
		if regexApi and not ctx.regexOpen and tbl and tbl:checksUseRegex() then
			ctx.regexOpen = true
			regexApi.budget({ steps = ctx.regexSteps, outputBytes = MAX_TEXT }, function()
				fn(self, st, ctx, res, tx)
			end)
		else
			fn(self, st, ctx, res, tx)
		end
	end

	-- The part of DB:run that runs in its pcall; open is the transaction it joins, if any.
	local function runBody(self, st, ctx, res, tx, open)
		local k = st.k
		if RUN[k] then
			if k == "insert" or k == "update" then
				onTarget(RUN[k], self, st, ctx, res, tx)
			else
				RUN[k](self, st, ctx, res, tx)
			end
			if ctx.keys or ctx.links then
				finishKeys(self, ctx, tx, ctx.target, res.lastInsertId)
			end
			local calls = ctx.calls
			if calls and res.data then
				chargeCall(calls, res.data)
			end
			if open then
				keep(tx, open)
			else
				-- the caller's check of a result, with rows or not, before the changes that
				-- gave it are kept
				local check = ctx.checkResult
				if check and next(tx.t) ~= nil then
					-- the result as the caller gets it
					res.lastInsertId = self.lastInsertId
					local why = check(res)
					if why then
						fail("%s", why)
					end
				end
				commit(tx)
			end
			-- OR FAIL: the rows changed before the broken constraint stay
			if res.failed then
				error(res.failed, 0)
			end
		elseif open then
			fail("CREATE, DROP, and ALTER can't run inside a transaction")
		elseif k == "createTable" then
			runCreateTable(self, st, ctx, tx.max)
		elseif k == "dropTable" then
			runDropTable(self, st, ctx, tx)
		elseif k == "createIndex" then
			runCreateIndex(self, st)
		elseif k == "dropIndex" then
			runDropIndex(self, st)
		elseif k == "alter" then
			onTarget(runAlter, self, st, ctx)
		end
		if k == "createTable" or k == "dropTable" or k == "alter" then
			Tr.renamed(st.name or st.table, st.newName)
		end
	end

	------------------------------------------------------------------------------
	-- Transaction statements
	--
	-- BEGIN, or SAVEPOINT with no transaction open, opens a transaction on the levels
	-- DB:transaction uses (see db_exec.luau's keep): its root holds what every level shares,
	-- and each SAVEPOINT adds a level, which RELEASE joins to the one below and ROLLBACK TO
	-- undoes. Unlike DB:transaction's, it stays open across calls and ticks, until COMMIT,
	-- ROLLBACK, RELEASE of the savepoint that opened it, a constraint failure under OR
	-- ROLLBACK, maxIdleTime without a statement, or a content reload of sql (see build). A
	-- level has its kind ("begin" or "savepoint") and a savepoint its name; DB:transaction's
	-- levels have no kind, and no transaction statement runs inside them.

	local TX_KINDS = {
		begin = true,
		commit = true,
		rollback = true,
		savepoint = true,
		release = true,
		rollbackTo = true,
	}

	DB.GATE_TX = "BEGIN, COMMIT, ROLLBACK, SAVEPOINT, and RELEASE don't run in logic gates:\n"
		.. "open a transaction from Lua, with sql's db:exec or db:transaction"
	DB.GATE_MANY = "a logic gate runs one statement at a time:\nrun several in one call "
		.. "from Lua, with sql's db:exec"
	P.gateMany = DB.GATE_MANY
	DB.GATE_OPEN = "database is locked:\na transaction opened with BEGIN or SAVEPOINT on this "
		.. "database hasn't ended"
	DB.IDLE = "the transaction was rolled back: no statement ran in it for %s ms (maxIdleTime)"
	DB.IN_FUNCTION = "BEGIN, COMMIT, ROLLBACK, SAVEPOINT, and RELEASE can't run inside "
		.. "db:transaction"
	DB.BROKEN = "the transaction was rolled back: %s"

	-- A clock with the database's maxTime, for the end of a db:transaction level and for
	-- undoing a whole transaction; nil when it has none.
	local function dbClock(self)
		local maxTime = self.options.maxTime or Database.defaults.maxTime
		return if maxTime == math.huge then nil else newClock(maxTime)
	end

	-- After a walk over a transaction's logs stopped part way (at a time limit): forgets every
	-- table it changed, which undoes all of it, as the storages hold none of its changes, and
	-- ends it. Levels of db:transaction that run inside it end as they return, and every
	-- statement in it until then fails with the message this returns.
	local function breakRoot(root, err): string
		local msg = string.format(DB.BROKEN, errText(err))
		root.broken = msg
		for tbl in root.versions do
			tbl:forget()
			if tbl.lockedBy == root.owner then
				tbl.lockedBy = false
			end
		end
		local owner = root.owner
		if OPEN[root] then
			OPEN[root] = nil
			local top = owner.tx
			if top and top.root == root and top.kind then
				owner.tx = false
			end
		end
		return msg
	end

	-- Ends a transaction opened by a statement with nothing written: undoes every level and
	-- lets other databases use its tables again. With a message, the next statement of its
	-- database raises it.
	local function abortRoot(root, msg: string?)
		if not OPEN[root] then
			return
		end
		OPEN[root] = nil
		local owner = root.owner
		local ck = dbClock(owner)
		local ok = pcall(function()
			local lvl = owner.tx
			while lvl and lvl.root == root and lvl.parent do
				undoLevel(lvl, ck)
				lvl = lvl.parent
			end
		end)
		if not ok then
			for tbl in root.versions do
				tbl:forget()
			end
		end
		pcall(endTransaction, root, true, if ok then ck else nil)
		if owner.tx and owner.tx.root == root then
			owner.tx = false
		end
		if msg then
			owner.txEnded = msg
		end
	end

	-- Rolls back a transaction opened by a statement that went maxIdleTime without one, unless
	-- a db:transaction function runs inside it now. Returns whether it did.
	function expireIdle(root): boolean
		local top = root.owner.tx
		if
			not OPEN[root]
			or not (top and top.root == root and top.kind)
			or os.clock() - root.used <= root.idle
		then
			return false
		end
		abortRoot(root, string.format(DB.IDLE, string.format("%g", root.idleMs)))
		return true
	end

	local function openRoot(self, kind: string, name: string?)
		local ms = self.options.maxIdleTime or Database.defaults.maxIdleTime
		local root = {
			owner = self,
			sizes = {},
			raw = {},
			counts = {},
			versions = {},
			names = {},
			used = os.clock(),
			idle = ms / 1000,
			idleMs = ms,
		}
		root.level = { t = {}, root = root, depth = 1, kind = kind, name = name }
		-- what a later build calls, with the code of this one
		root.abort = function(msg)
			abortRoot(root, msg)
		end
		root.expire = function()
			return expireIdle(root)
		end
		OPEN[root] = true
		self.tx = root.level
	end

	-- Writes what the transaction changed and ends it. When the write fails, the transaction
	-- ends all the same (see endTransaction), and so it does when joining its savepoints runs
	-- out of time.
	local function commitRoot(self, root)
		local lvl = self.tx
		local ok, err = pcall(function()
			while lvl.parent do
				joinLevel(lvl, run.clock)
				lvl = lvl.parent
			end
		end)
		if not ok then
			breakRoot(root, err)
			error(err, 0)
		end
		OPEN[root] = nil
		self.tx = false
		endTransaction(root)
	end

	-- The innermost open savepoint with this name, its letters' case aside, as in SQLite.
	local function findSavepoint(top, name: string)
		local lname = string.lower(name)
		local lvl = top
		while lvl do
			if lvl.kind == "savepoint" and string.lower(lvl.name) == lname then
				return lvl
			end
			lvl = lvl.parent
		end
		fail("no such savepoint: %s", name)
	end

	-- Runs a transaction statement, with the statement's clock for a commit.
	local function runTx(self, st, clock)
		local top = self.tx
		if top and not top.kind then
			fail("%s", DB.IN_FUNCTION)
		end
		local k = st.k
		-- a transaction rolled back while a db:transaction level ran inside it ends here
		if top and top.root.broken then
			local msg = top.root.broken
			self.tx = false
			top = false
			if k == "rollback" then
				return
			elseif k ~= "begin" then
				fail("%s", msg)
			end
		end
		if k == "begin" then
			if top then
				fail("cannot start a transaction within a transaction")
			end
			openRoot(self, "begin")
		elseif k == "savepoint" then
			if not top then
				openRoot(self, "savepoint", st.name)
			elseif top.depth >= LIMITS.transactions then
				fail("transactions nested too deeply: the most is %d levels", LIMITS.transactions)
			else
				self.tx = {
					t = {},
					parent = top,
					root = top.root,
					depth = top.depth + 1,
					kind = "savepoint",
					name = st.name,
				}
			end
		elseif k == "rollbackTo" then
			if not top then
				fail("no such savepoint: %s", st.name)
			end
			local target = findSavepoint(top, st.name)
			local ok, err = pcall(function()
				local lvl = top
				while lvl ~= target do
					undoLevel(lvl, clock)
					lvl = lvl.parent
				end
				undoLevel(target, clock)
			end)
			if not ok then
				fail("%s", breakRoot(top.root, err))
			end
			self.tx = target
		elseif k == "rollback" then
			if not top then
				fail("cannot rollback - no transaction is active")
			end
			abortRoot(top.root)
		else
			if not top then
				if k == "release" then
					fail("no such savepoint: %s", st.name)
				end
				fail("cannot commit - no transaction is active")
			end
			local root = top.root
			if k == "release" then
				local target = findSavepoint(top, st.name)
				if target.parent then
					local ok, err = pcall(function()
						local lvl = top
						while lvl ~= target.parent do
							joinLevel(lvl, clock)
							lvl = lvl.parent
						end
					end)
					if not ok then
						fail("%s", breakRoot(root, err))
					end
					self.tx = target.parent
					return
				end
			end
			local outer = run.clock
			run.clock = clock
			local ok, err = pcall(commitRoot, self, root)
			run.clock = outer
			if not ok then
				error(err, 0)
			end
		end
	end

	-- Runs one statement; raises { dbError = message } on failure, with nothing changed (in
	-- an open transaction, the statement's own changes undone). deadline, when given, is when
	-- the call that holds this statement runs out of its maxTime, and calls what the results
	-- of the call's statements hold so far (see chargeCall).
	local function runOne(self, sql: string, params, opts, deadline: number?, calls)
		local o = self.options
		local D = Database.defaults
		local maxTime = opts.maxTime or o.maxTime or D.maxTime
		local clock = newClock(
			if maxTime == math.huge then nil else maxTime,
			opts.maxLikeSteps or o.maxLikeSteps
		)
		if deadline then
			clock.deadline = deadline
		end
		local open = self.tx
		if open and open.kind and expireIdle(open.root) then
			open = false
		end

		local st = parse(sql, clock)
		local k = st.k
		-- a transaction rolled back while a db:transaction level ran inside it: once none does,
		-- it ends at its next statement
		if open and open.root.broken and not TX_KINDS[k] then
			if open.kind then
				self.tx = false
			end
			fail("%s", open.root.broken)
		end
		if opts.oneStatement then
			if TX_KINDS[k] then
				fail("%s", DB.GATE_TX)
			elseif open and OPEN[open.root] then
				fail("%s", DB.GATE_OPEN)
			end
		elseif self.txEnded then
			local msg = self.txEnded
			self.txEnded = false
			if k ~= "begin" then
				fail("%s", msg)
			end
		end
		local res = { changes = 0, lastInsertId = self.lastInsertId, kind = k, scanned = 0 }
		if TX_KINDS[k] then
			local ok, err = pcall(runTx, self, st, clock)
			if self.tx and self.tx.kind then
				self.tx.root.used = os.clock()
			end
			if not ok then
				error(err, 0)
			end
			return res
		end
		local regexSteps = opts.maxRegexSteps or o.maxRegexSteps or D.maxRegexSteps
		if maxTime and maxTime ~= math.huge then
			regexSteps =
				math.min(regexSteps, math.max(1000, math.floor(maxTime * REGEX_STEPS_PER_MS)))
		end
		local ctx, tx
		-- what one run of the statement works with
		local function start(regexOpen: boolean)
			ctx = {
				params = params,
				regexSteps = regexSteps,
				regexOpen = regexOpen,
				scanned = 0,
				maxScan = opts.maxScan or o.maxScan or D.maxScan,
				maxResult = opts.maxResult or o.maxResult or D.maxResult,
				maxResultBytes = opts.maxResultBytes or o.maxResultBytes or D.maxResultBytes,
				clock = clock,
				calls = calls,
				checkResult = opts.checkResult,
			}
			tx = { t = {}, n = 0, max = opts.maxWrite or o.maxWrite or D.maxWrite }
		end
		local regex = regexApi
		start(regex ~= nil and st.usesRegex == true)
		-- reading the wired gates counts toward the statement's time
		self:refresh()
		if clock and os.clock() > clock.deadline then
			overTime(clock)
		end
		-- the statement's database and context, which subqueries compile against
		local outer, outerDb, outerCtx = run.clock, run.db, run.ctx
		run.clock, run.db, run.ctx = clock, self, ctx
		-- one regex budget for the whole statement, and regex output no longer than a text value
		local ok, err
		if ctx.regexOpen then
			ok, err = pcall(regex.budget, { steps = regexSteps, outputBytes = MAX_TEXT }, function()
				runBody(self, st, ctx, res, tx, open)
			end)
		else
			ok, err = pcall(runBody, self, st, ctx, res, tx, open)
		end
		if err == NEEDS_REGEX then
			-- a foreign key action came to a CHECK constraint with REGEXP and no budget was
			-- open: the statement runs again from the start, in one
			rollback(tx)
			self.lastInsertId = res.lastInsertId
			res = { changes = 0, lastInsertId = res.lastInsertId, kind = k, scanned = 0 }
			start(true)
			run.ctx = ctx
			local function again()
				runBody(self, st, ctx, res, tx, open)
			end
			if regex then
				local limits = { steps = regexSteps, outputBytes = MAX_TEXT }
				ok, err = pcall(regex.budget, limits, again)
			else
				ok, err = pcall(again)
			end
		end
		run.clock, run.db, run.ctx = outer, outerDb, outerCtx
		if open and OPEN[open.root] then
			open.root.used = os.clock()
		end
		if not ok then
			rollback(tx)
			-- OR ROLLBACK: a broken constraint rolls back the whole transaction opened by a
			-- statement, as in SQLite; inside db:transaction it undoes the statement alone
			if st.orAction == "rollback" and open and open.kind and isConstraintError(err, ctx) then
				abortRoot(open.root)
			end
			error(err, 0)
		end
		res.lastInsertId = self.lastInsertId
		res.kind = k
		res.scanned = ctx.scanned
		return res
	end

	-- Runs one statement of a call's text, which starts at byte start of it: an error's place in
	-- the statement becomes its place in the text.
	local function runPiece(start: number, self, ...)
		local ok, res = pcall(runOne, self, ...)
		if not ok then
			if type(res) == "table" and res.position then
				res.position += start - 1
			end
			error(res, 0)
		end
		return res
	end

	-- Runs the statements of sql in order; raises { dbError = message, position = where in sql
	-- the error is, if it has a place (see failAt) } at the first that fails, which undoes only
	-- its own changes (what the ones before it did stays done, as in SQLite), and the rest
	-- don't run. Returns the last statement's result, which with more than one statement has
	-- results, every statement's result in order. The statements, at most LIMITS.statements,
	-- share one maxTime, checked before each, and their results one maxResult and
	-- maxResultBytes; each has the other limits on its own.
	function DB:run(sql: string, params, opts)
		if type(sql) ~= "string" then
			fail("SQL must be text")
		end
		opts = opts or NO_OPTS
		if not string.find(sql, ";", 1, true) then
			return runOne(self, sql, params, opts)
		end
		local maxTime = opts.maxTime or self.options.maxTime or Database.defaults.maxTime
		local deadline = if maxTime == math.huge then nil else os.clock() + maxTime / 1000
		local ck = if deadline then { deadline = deadline, ms = maxTime } else nil
		local pieces, starts = split(sql, ck)
		local count = #pieces
		if count == 0 then
			fail("empty statement")
		elseif count == 1 then
			return runPiece(starts[1], self, pieces[1], params, opts)
		elseif opts.oneStatement then
			fail("%s", DB.GATE_MANY)
		elseif count > LIMITS.statements then
			fail("too many statements in one call: the most is %d", LIMITS.statements)
		end
		local o, D = self.options, Database.defaults
		local calls = {
			rows = 0,
			bytes = 0,
			maxRows = opts.maxResult or o.maxResult or D.maxResult,
			maxBytes = opts.maxResultBytes or o.maxResultBytes or D.maxResultBytes,
		}
		local results = table.create(count)
		for i, piece in pieces do
			-- a statement checks the time only every so often, so a short one may never
			if ck and os.clock() > deadline then
				overTime(ck)
			end
			results[i] = runPiece(starts[i], self, piece, params, opts, deadline, calls)
		end
		local last = results[count]
		last.results = results
		return last
	end

	local function toLuaValue(v)
		if v == NULL then
			return nil
		end
		return v
	end

	-- Runs fn(db) with every statement it runs on this database in one transaction: it commits
	-- when fn returns (returning what fn returned) and rolls back when fn raises (raising the
	-- same error). fn runs in one go: a yield in it raises an error, and the transaction rolls
	-- back. A statement that fails inside it undoes only itself. A transaction started inside
	-- fn joins this one: its changes commit with this one's, and when its function raises,
	-- only its own changes are undone. Until the transaction ends, other databases that use a
	-- table it changed fail with "database is locked", and schema statements fail in it.
	-- Transactions nest at most LIMITS.transactions levels deep, as each level runs fn in a
	-- coroutine of its own and the C stack has room for only so many. clock, for _each, is what
	-- the commit counts against; its errors are then raised as they are.
	function DB:transaction(fn, clock)
		if type(fn) ~= "function" then
			error("db:transaction takes a function", 2)
		end
		local parent = self.tx
		local depth = if parent then parent.depth + 1 else 1
		if depth > LIMITS.transactions then
			error(
				string.format(
					"transactions nested too deeply: the most is %d levels",
					LIMITS.transactions
				),
				2
			)
		end
		local root = if parent
			then parent.root
			else { owner = self, sizes = {}, raw = {}, counts = {}, versions = {}, names = {} }
		local level = { t = {}, parent = parent, root = root, depth = depth }
		if not parent then
			root.level = level
		end
		self.tx = level
		local co = coroutine.create(fn)
		local r = table.pack(coroutine.resume(co, self))
		-- a coroutine that couldn't start (the C stack is full) fails without running fn
		local yielded = r[1] and coroutine.status(co) ~= "dead"
		if coroutine.status(co) ~= "dead" then
			pcall(coroutine.close, co)
		end
		self.tx = parent or false
		local failed = yielded or not r[1]
		if OPEN[root] then
			root.used = os.clock()
		end
		if root.broken then
			-- rolled back already (see breakRoot); a transaction opened by a statement around
			-- this level ends with it
			if parent and parent.kind then
				self.tx = false
			end
			if not failed then
				error(root.broken, 2)
			end
		elseif parent then
			local ok, err = pcall(if failed then undoLevel else joinLevel, level, dbClock(self))
			if not ok then
				local msg = breakRoot(root, err)
				if parent.kind then
					self.tx = false
				end
				if not failed then
					error(msg, 2)
				end
			end
		elseif failed then
			endTransaction(root, true, dbClock(self))
		else
			local outer = run.clock
			run.clock = clock or dbClock(self)
			local ok, err = pcall(endTransaction, root)
			run.clock = outer
			if not ok and clock then
				error(err, 0)
			elseif not ok then
				error(errText(err), 2)
			end
		end
		if yielded then
			error("a transaction can't wait or yield: it was rolled back", 2)
		elseif not r[1] then
			error(r[2], 0)
		end
		return table.unpack(r, 2, r.n)
	end

	-- A result of DB:run in exec's form.
	local function execResult(res)
		local rows = {}
		if res.data then
			local cols = res.columns
			for i, vals in res.data do
				local r = {}
				for j, name in cols do
					r[name] = toLuaValue(vals[j])
				end
				rows[i] = r
			end
		end
		return {
			columns = res.columns or {},
			rows = rows,
			values = res.data or {},
			changes = res.changes,
			lastInsertId = res.lastInsertId,
		}
	end

	-- Runs statements. Returns the last one's { columns, rows (column name -> value, NULL as
	-- nil), values (arrays, NULL as Database.NULL), changes, lastInsertId }, with results,
	-- every statement's result, when there is more than one; raises an error message.
	function DB:exec(sql: string, params, opts)
		local ok, res = pcall(self.run, self, sql, params, opts)
		if not ok then
			error(errText(res), 2)
		end
		local out = execResult(res)
		local list = res.results
		if list then
			local results = table.create(#list)
			for i = 1, #list - 1 do
				results[i] = execResult(list[i])
			end
			results[#list] = out
			out.results = results
		end
		return out
	end

	-- Runs a query and returns its rows (column name -> value) and column names.
	function DB:query(sql: string, params, opts)
		local ok, res = pcall(self.exec, self, sql, params, opts)
		if not ok then
			error(res, 2)
		end
		return res.rows, res.columns
	end

	-- Like run, but returns false, the error message, and where in sql the error is (a byte
	-- index from 1, or nil) instead of raising.
	function DB:try(sql: string, params, opts)
		local ok, res = pcall(self.run, self, sql, params, opts)
		if not ok then
			return false, errText(res), errPosition(res)
		end
		return true, res
	end

	-- Runs the one statement sql once for each of count tables of parameters, which paramsOf(i)
	-- gives, in one transaction and within opts.maxTime milliseconds in all. Returns true, or
	-- with nothing changed false, why, where in sql the error is (a byte index, or nil), and
	-- which run it came in. As for a trigger in SQLite, the newest row id stays as it was.
	function DB:_each(sql: string, count: number, paramsOf, opts)
		local at, last = 0, self.lastInsertId
		local clock = newClock(opts.maxTime)
		local ok, err = pcall(function()
			local text, start = sql, 1
			if string.find(sql, ";", 1, true) then
				local pieces, starts = split(sql, clock)
				if #pieces == 0 then
					fail("empty statement")
				elseif #pieces > 1 then
					fail("%s", DB.GATE_MANY)
				end
				text, start = pieces[1], starts[1]
			end
			self:transaction(function()
				for i = 1, count do
					at = i
					if os.clock() > clock.deadline then
						overTime(clock)
					end
					runPiece(start, self, text, paramsOf(i), opts, clock.deadline)
				end
			end, clock)
		end)
		self.lastInsertId = last
		if ok then
			return true
		end
		return false, errText(err), errPosition(err), at
	end

	function DB:tableNames(): { string }
		self:refresh()
		local out = {}
		for _, st in self:allTables() do
			table.insert(out, st.name)
		end
		return out
	end

	-- Keyed access to one table by row id.
	local Handle = {}
	Handle.__index = Handle

	-- opts (as for exec) apply to every statement the handle runs.
	function DB:table(name: string, opts)
		return setmetatable({ db = self, name = name, opts = opts }, Handle)
	end

	-- A name as a quoted SQL identifier: "my ""table""" for my "table".
	local function quoteName(n: string): string
		return '"' .. string.gsub(n, '"', '""') .. '"'
	end

	-- Runs one statement for handle h; an error is raised as DB:run gives it.
	local function runFor(h, sql: string, params)
		return execResult(h.db:run(sql, params, h.opts))
	end

	-- fn as a method that raises its error's message at the line that calls it, not here.
	local function method(fn)
		local function done(ok: boolean, ...)
			if not ok then
				error(errText((...)), 3)
			end
			return ...
		end
		return function(self, ...)
			return done(pcall(fn, self, ...))
		end
	end

	Handle.get = method(function(self, id)
		local sql = "SELECT * FROM " .. quoteName(self.name) .. " WHERE rowid = ?"
		return runFor(self, sql, { id }).rows[1]
	end)

	local function isNew(id): boolean
		return id == nil or id == 0 or id == I0
	end

	local function setRow(self, id, values)
		local cols, vals = {}, {}
		for k, v in values do
			table.insert(cols, quoteName(k))
			table.insert(vals, v)
		end
		if
			not isNew(id)
			and runFor(
				self,
				"SELECT rowid FROM " .. quoteName(self.name) .. " WHERE rowid = ?",
				{ id }
			).rows[1]
		then
			if #cols == 0 then
				return id
			end
			local sets = {}
			for i, c in cols do
				sets[i] = c .. " = ?"
			end
			table.insert(vals, id)
			runFor(
				self,
				"UPDATE "
					.. quoteName(self.name)
					.. " SET "
					.. table.concat(sets, ", ")
					.. " WHERE rowid = ?",
				vals
			)
			return id
		end
		if not isNew(id) then
			table.insert(cols, 1, "rowid")
			table.insert(vals, 1, id)
		end
		local res
		if #cols == 0 then
			res = runFor(self, "INSERT INTO " .. quoteName(self.name) .. " DEFAULT VALUES")
		else
			local marks = table.create(#cols, "?")
			res = runFor(
				self,
				"INSERT INTO "
					.. quoteName(self.name)
					.. " ("
					.. table.concat(cols, ", ")
					.. ") VALUES ("
					.. table.concat(marks, ", ")
					.. ")",
				vals
			)
		end
		return res.lastInsertId
	end

	-- Updates the row with this id, or adds it; id nil or 0 adds a new row. Returns the id.
	Handle.set = method(setRow)

	-- As set, for the Set Row gate: returns true and the id, or false and the error message.
	function Handle:trySet(id, values)
		local ok, res = pcall(setRow, self, id, values)
		return ok, if ok then res else errText(res)
	end

	Handle.delete = method(function(self, id): boolean
		local sql = "DELETE FROM " .. quoteName(self.name) .. " WHERE rowid = ?"
		return runFor(self, sql, { id }).changes > 0
	end)

	Handle.count = method(function(self, where: string?)
		local sql = "SELECT count(*) FROM " .. quoteName(self.name)
		if where and where ~= "" then
			sql ..= " WHERE " .. where
		end
		return runFor(self, sql).values[1][1]
	end)

	-- Calls callback(event, rows) after each statement that changes rows of the table, once the
	-- change is saved, on the next tick: event is "insert", "update", or "delete", and each of
	-- rows has id, old, and new, the row's values by column name before and after (nil where
	-- there are none), and oldId when an UPDATE changed the id. The table is the one with the
	-- handle's name, also when it is made later. Returns a function that stops it.
	Handle.onChange = method(function(self, callback)
		if type(callback) ~= "function" then
			fail("table:onChange takes a function")
		end
		local w = Tr.onChange(self.db, self.name, callback)
		return function()
			Tr.stop(w)
		end
	end)

	-- How many rows a table holds outside the open transaction that has changed it: the rows
	-- it holds less those the transaction added, plus those it removed.
	local function committedCount(st): number
		local owner = st.lockedBy
		local top = owner and owner.tx
		if not top then
			return st.count
		end
		local levels = {}
		while top do
			table.insert(levels, top)
			top = top.parent
		end
		local first = {}
		for i = #levels, 1, -1 do
			local t = levels[i].t[st]
			if t then
				for rowid, old in t do
					if first[rowid] == nil then
						first[rowid] = old
					end
				end
			end
		end
		local count, rows = st.count, st.rows
		for rowid, old in first do
			if not old and rows[rowid] then
				count -= 1
			elseif old and not rows[rowid] then
				count += 1
			end
		end
		return count
	end

	-- The names of the other tables a table's foreign keys point at, each once, or nil when it
	-- has none.
	local function referencesOf(st)
		if #st.fkeys == 0 then
			return nil
		end
		local out, seen = {}, { [string.lower(st.name or "")] = true }
		for _, fk in st.fkeys do
			local lname = string.lower(fk.parent)
			if not seen[lname] then
				seen[lname] = true
				table.insert(out, fk.parent)
			end
		end
		return out
	end

	-- What a storage (or a Map Var) holds: status ("empty", "ok", "loading" or "bad"), name,
	-- rows, error, corrupt rows, writes, entries (storage keys), references (the tables its
	-- foreign keys point at) and version (changes whenever what was read changes). With cached
	-- set, it answers from the last read when there was one. A read decodes for at most maxTime
	-- milliseconds (Database.defaults.maxReadTime); a bigger change leaves the table "loading",
	-- and each later read goes on with it.
	local function inspect(storage, cached: boolean?, maxTime: number?)
		if type(storage) ~= "table" then
			storage = mapStorage(storage)
		end
		local st = stateFor(storage)
		if not (cached and st.synced and st.status ~= "stale") then
			st:sync(maxTime)
		end
		local err = st.error
		if not err and st.corrupt > 0 then
			err = string.format("%d unreadable rows; the last: %s", st.corrupt, st.corruptNote)
		end
		local entries = 0
		for _ in st.entries do
			entries += 1
		end
		return {
			status = st.status,
			name = st.name,
			rows = committedCount(st),
			error = err,
			corrupt = st.corrupt,
			compressed = st.packed,
			references = referencesOf(st),
			writes = st.writes,
			entries = entries,
			version = st.version,
		}
	end

	return {
		compare = compare,
		decodeValue = decodeValue,
		encodeValue = encodeValue,
		forget = forget,
		fromLua = fromLua,
		inspect = inspect,
		kindOf = kindOf,
		mapStorage = mapStorage,
		memory = memory,
		memoryStorage = memoryStorage,
		new = new,
		open = open,
		pageStorage = pageStorage,
		parse = parse,
		expireIdle = function()
			local list = {}
			for root in OPEN do
				table.insert(list, root)
			end
			for _, root in list do
				if root.expire then
					pcall(root.expire)
				end
			end
		end,
		quoteName = quoteName,
		setDatetime = P.dates.setDatetime,
		setId = P.extras.setId,
		setJson = setJson,
		setPack = St.setPack,
		setRegex = setRegex,
		setTasks = function(api)
			P.tasks = api
		end,
		setValueMakers = setValueMakers,
		stateCount = stateCount,
		stateFor = stateFor,
		sweep = sweep,
		textOf = textOf,
		toLua = toLuaValue,
		triggers = Tr,
		-- the scalar functions' and the statements' parts, for tests
		_functions = P.functions,
		_exec = P.exec,
	}
end

------------------------------------------------------------------------------
-- The build

-- the instance the functions below forward to, and the parts' load time it was built from
local inst
local madeStamp

local function build()
	-- a database made before keeps the code it was made with, so its open transactions end
	-- here, with that code
	local list = {}
	for root in OPEN do
		table.insert(list, root)
	end
	for _, root in list do
		if root.abort then
			pcall(root.abort, RELOADED)
		end
		OPEN[root] = nil
	end
	madeStamp = Stamp.loaded
	local P = {
		NULL = NULL,
		fail = fail,
		failAt = failAt,
		errText = errText,
		triggerState = TRIGGER_STATE,
		tasks = tasksApi,
		LIMITS = LIMITS,
		defaults = Database.defaults,
		-- the running statement's clock (db_values' newClock): reading its tables counts against
		-- its time limit; and its database and context, which subqueries compile against
		run = { clock = nil, db = nil, ctx = nil, keyBytes = 0 },
		PAGE_LIMIT = PAGE_LIMIT,
		MAX_ROWID = MAX_ROWID,
		MAX_TABLE_ROWS = MAX_TABLE_ROWS,
		MAX_TABLE_BYTES = MAX_TABLE_BYTES,
		MAX_TABLE_PAGES = MAX_TABLE_PAGES,
		MAX_TEXT = MAX_TEXT,
	}
	P.values = Values.make(P)
	P.values.setValueMakers(vectorMaker, colorMaker)
	P.parser = Parser.make(P)
	P.triggers = Triggers.make(P)
	P.storage = Storage.make(P)
	P.storage.setPack(packApi)
	P.functions = Functions.make(P)
	P.functions.setRegex(regexApi)
	P.json = JsonFunctions.make(P)
	P.json.setJson(jsonApi)
	P.dates = Dates.make(P)
	P.dates.setDatetime(datetimeApi)
	P.extras = Extras.make(P)
	P.extras.setId(idApi)
	P.compile = Compile.make(P)
	P.keys = Keys.make(P)
	P.exec = Exec.make(P)
	P.schema = Schema.make(P)
	inst = makeDatabases(P)
end

build()

------------------------------------------------------------------------------
-- The functions
--
-- Each one first rebuilds when a reload has changed a part. A build that fails keeps the
-- instance it had and isn't tried again until a part changes once more.

-- Makes the code use the NULL of an earlier run of this module, so that after a content
-- reload, values and code that kept Database.NULL still compare equal to the NULL it makes.
-- The caller puts it in Database.NULL of the table it holds: a reload copies this module's
-- table into the one other modules hold once, so later writes here don't reach it.
-- A different NULL rebuilds the instance with it.
function Database.keepNull(v)
	if v ~= NULL then
		NULL = v
		build()
	end
end

-- The instance the functions here forward to, built again first when a part has changed.
-- api.luau compares it with the one it saw last to learn that a reload happened.
function Database._instance()
	if Stamp.loaded ~= madeStamp then
		build()
	end
	return inst
end

-- The SQL kind of a value: "null", "integer", "real", "text", "boolean", "vector", "color".
function Database.kindOf(v): string
	if Stamp.loaded ~= madeStamp then
		build()
	end
	return inst.kindOf(v)
end

-- A value as text, as SQLite prints it; nil for NULL.
function Database.textOf(v): string?
	if Stamp.loaded ~= madeStamp then
		build()
	end
	return inst.textOf(v)
end

-- SQLite ordering: NULL < numbers < text < others. Returns -1, 0 or 1.
function Database.compare(a, b): number
	if Stamp.loaded ~= madeStamp then
		build()
	end
	return inst.compare(a, b)
end

-- A parameter or Lua value as a SQL value.
function Database.fromLua(v)
	if Stamp.loaded ~= madeStamp then
		build()
	end
	return inst.fromLua(v)
end

-- A value as its tagged text in a page (see the format above).
function Database.encodeValue(v): string
	if Stamp.loaded ~= madeStamp then
		build()
	end
	return inst.encodeValue(v)
end

-- A value from its tagged text; nil when the text isn't one.
function Database.decodeValue(s: string)
	if Stamp.loaded ~= madeStamp then
		build()
	end
	return inst.decodeValue(s)
end

-- Parses one statement. With a clock (db_values' newClock), the work counts against its time limit.
function Database.parse(sql: string, ck)
	if Stamp.loaded ~= madeStamp then
		build()
	end
	return inst.parse(sql, ck)
end

-- A storage over a Lua table, for tests and scratch databases.
function Database.memoryStorage()
	if Stamp.loaded ~= madeStamp then
		build()
	end
	return inst.memoryStorage()
end

-- A storage over anything with a read-write `value` map, such as the game's Map Var.
function Database.mapStorage(mapVar)
	if Stamp.loaded ~= madeStamp then
		build()
	end
	return inst.mapStorage(mapVar)
end

-- A storage over the Header and Page1 to Page<pages> text fields of an object, and the next
-- pages in each of more ({ { object, pages } }), such as the SQL Table Storage brick's
-- components: a write sets only the pages it changed.
function Database.pageStorage(obj, pages: number, more)
	if Stamp.loaded ~= madeStamp then
		build()
	end
	return inst.pageStorage(obj, pages, more)
end

-- provider: { slots = function() -> { { storage, name? } }, create = function(name) -> slot? }
function Database.new(provider, options)
	if Stamp.loaded ~= madeStamp then
		build()
	end
	return inst.new(provider, options)
end

-- A database of tables kept in memory; CREATE TABLE makes a storage.
function Database.memory(options)
	if Stamp.loaded ~= madeStamp then
		build()
	end
	return inst.memory(options)
end

-- A database of one table in one storage: a storage, or a Map Var.
function Database.open(spec, options)
	if Stamp.loaded ~= madeStamp then
		build()
	end
	return inst.open(spec, options)
end

-- The table state of a storage: what was read from it, kept by storage key.
function Database.stateFor(storage)
	if Stamp.loaded ~= madeStamp then
		build()
	end
	return inst.stateFor(storage)
end

-- Drops what was read from the storage with this key (a Map Var, say, once it is gone).
function Database.forget(key)
	if Stamp.loaded ~= madeStamp then
		build()
	end
	return inst.forget(key)
end

-- How many storage keys that aren't Lua tables (Map Vars) have a read state.
function Database.stateCount(): number
	if Stamp.loaded ~= madeStamp then
		build()
	end
	return inst.stateCount()
end

-- Drops the read state of every storage key for which gone(key) is true.
function Database.sweep(gone)
	if Stamp.loaded ~= madeStamp then
		build()
	end
	return inst.sweep(gone)
end

-- Rolls back each transaction opened with BEGIN or SAVEPOINT that went its database's
-- maxIdleTime without a statement. sql's gates call it every tick.
function Database._expireIdle()
	if next(OPEN) == nil then
		return
	end
	if Stamp.loaded ~= madeStamp then
		build()
	end
	inst.expireIdle()
end

-- A value as Lua has it: NULL as nil.
function Database.toLua(v)
	if Stamp.loaded ~= madeStamp then
		build()
	end
	return inst.toLua(v)
end

-- A name as a quoted SQL identifier: "my ""table""" for my "table".
function Database.quoteName(n: string): string
	if Stamp.loaded ~= madeStamp then
		build()
	end
	return inst.quoteName(n)
end

-- What a storage (or a Map Var) holds: status, name, rows, error, and more (see makeDatabases).
function Database.inspect(storage, cached: boolean?, maxTime: number?)
	if Stamp.loaded ~= madeStamp then
		build()
	end
	return inst.inspect(storage, cached, maxTime)
end

-- Makes decodeValue build vectors and colors with these (nil: the game's Vector3 and Color).
function Database.setValueMakers(vec, col)
	if Stamp.loaded ~= madeStamp then
		build()
	end
	vectorMaker, colorMaker = vec, col
	inst.setValueMakers(vec, col)
end

-- The part that knows who listens to which table (db_triggers.luau), for sql's gates and tests.
function Database._triggers()
	if Stamp.loaded ~= madeStamp then
		build()
	end
	return inst.triggers
end

-- Gives the callbacks of table:onChange what they need of the game (nil: they run in plain
-- coroutines and print their errors): spawn(fn), log(message), and owner(), which returns
-- alive() and stop() for the mod that is running.
function Database._setTasks(api)
	if Stamp.loaded ~= madeStamp then
		build()
	end
	tasksApi = api
	inst.setTasks(api)
end

-- Gives REGEXP and the regexp_ functions the regex API (nil: they fail with a message that
-- says regex is needed).
function Database.setRegex(api)
	if Stamp.loaded ~= madeStamp then
		build()
	end
	regexApi = api
	inst.setRegex(api)
end

-- Gives compressed pages lib_pack's API (nil: a table that asks for them, and one that has
-- them, fails with a message that says lib_pack is needed).
function Database.setPack(api)
	if Stamp.loaded ~= madeStamp then
		build()
	end
	packApi = api
	inst.setPack(api)
end

-- Gives the date and time functions lib_datetime's API (nil: they fail with a message that
-- says lib_datetime is needed).
function Database.setDatetime(api)
	if Stamp.loaded ~= madeStamp then
		build()
	end
	datetimeApi = api
	inst.setDatetime(api)
end

-- Gives uuid(), uuid7(), and ulid() lib_id's API (nil: they fail with a message that says
-- lib_id is needed).
function Database.setId(api)
	if Stamp.loaded ~= madeStamp then
		build()
	end
	idApi = api
	inst.setId(api)
end

-- Gives the JSON functions, -> and ->> the json API (nil: they fail with a message that says
-- json is needed).
function Database.setJson(api)
	if Stamp.loaded ~= madeStamp then
		build()
	end
	jsonApi = api
	inst.setJson(api)
end

return Database
