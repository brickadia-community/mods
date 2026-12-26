--!nonstrict
-- Checks of sql's logic gates and storages with stand-ins for components: Vars that hold a
-- table, the Compress rule, the run count, the per-owner caps on SQL Table and SQL Database
-- gates and the billing of the look for removed ones, SQL Count Rows, results checked once
-- before their changes are kept, text a storage can't keep, page keys, a row id on two
-- pages, switching a big table's form within the time limit, and SQL Execute's runs through
-- the gate runner. check(name, ok, detail) counts each check; spawn(fn) runs fn in a task
-- the test run waits for.

local Database = require("../api")
local Gates = require("../gates")
local Test = require("@lib_helpers/server/test")

return function(check: (string, any, any?) -> any, spawn: ((() -> ()) -> ())?)
	-- a stand-in Map Var, SQL Table gate and SQL Database gate
	local function var(value)
		return { type = { name = "MapVar" }, alive = true, value = value or {} }
	end
	local function tableGate(mv, fields)
		local f = { type = { name = "sql:table" }, alive = true, Storage = mv, TableName = "" }
		for k, v in fields or {} do
			f[k] = v
		end
		return (Test.stand(f))
	end
	-- lib_helpers with stand-in owners: each gate's fakeOwner, no owner restricted but PUBLIC,
	-- and PUBLIC only with countPublic while enforced() is true
	local function ownerHelpers(enforced: () -> boolean)
		local function restricted(x, options): boolean
			local owner = if type(x) == "number" then x else x.fakeOwner
			return enforced()
				and owner == 0
				and type(options) == "table"
				and options.countPublic == true
		end
		return setmetatable({
			ownerOf = function(g)
				return g.fakeOwner
			end,
			restricted = restricted,
			limitFor = function(x, normal, restrictedLimit, options)
				return if restricted(x, options) then restrictedLimit else normal
			end,
		}, { __index = require("@lib_helpers/server/api") })
	end
	local function hubGate(tables)
		local wires = {}
		local hub =
			Test.stand({ type = { name = "sql:database" }, alive = true, outputWires = wires })
		for _, t in tables do
			t.Database = hub
			table.insert(wires, { target = t })
		end
		return hub
	end
	-- the result of a statement, or nil when it fails
	local function result(db, sql: string)
		local ok, r = db:try(sql)
		return if ok then r else nil
	end
	-- how many rows table p holds
	local function countOf(db): number?
		local r = result(db, "SELECT count(*) FROM p")
		return if r then integer.tonumber(r.data[1][1]) else nil
	end
	local function has(text, part: string): boolean
		return string.find(tostring(text), part, 1, true) ~= nil
	end
	local made = {}
	local function forgetLater(...)
		for _, c in { ... } do
			table.insert(made, c)
		end
	end

	-- Vars that hold a table ----------------------------------------------------------------
	local wired = var()
	local wiredTable = tableGate(wired)
	wired.outputWires = { { target = wiredTable } }
	check("a Map Var wired to a table gate's Storage holds a table", Database.isTableStorage(wired))
	check("a Map Var of its own doesn't", not Database.isTableStorage(var()))

	local store = var()
	forgetLater(store, wired, wiredTable)
	assert(Database.attach(store):try("CREATE TABLE p (id INTEGER PRIMARY KEY, v TEXT)"))
	check("a Map Var sql read a table from holds one", Database.isTableStorage(store))
	local before = table.clone(store.value)
	local c = Test.stand({ SQL = "SELECT 1 AS a", Row = store })
	Gates.runGate(c, "query_one_advanced")
	check(
		"a gate whose Row holds a table fails at once",
		has(c.Error, "Row is wired to the storage of a table"),
		c.Error
	)
	check("and the table is kept", Test.eq(store.value, before), Test.show(store.value))
	check(
		"a result for a Var that holds a table isn't written",
		has(Gates.storageWrite({ { store, {}, "Row" } }), "Row is wired")
			and Gates.storageWrite({ { var(), {}, "Row" } }) == nil
	)

	-- the Compress rule ---------------------------------------------------------------------
	local packed = var()
	local plain = tableGate(packed, { Compress = false })
	local packing = tableGate(packed, { Compress = true })
	packed.outputWires = { { target = plain }, { target = packing } }
	check(
		"a table is compressed when any of its gates says so",
		Database.compressOf(plain, packed) and Database.compressOf(packing, packed)
	)
	packing.Compress = false
	check("and plain when none does", not Database.compressOf(plain, packed))

	-- without lib_pack, only the tables that are to be compressed fail, and each of their
	-- gates says why
	local hadPack, packApi = Database.hasPack(), nil
	do
		local okPack, api = pcall(require, "@lib_pack/server/api")
		packApi = if okPack then api else nil
	end
	local loose, tight = var(), var()
	-- tight's pages are plain still: it asks for compression from its next write on
	local looseTable, tightTable = tableGate(loose), tableGate(tight, { Compress = false })
	local tightOther = tableGate(tight)
	loose.outputWires = { { target = looseTable } }
	tight.outputWires = { { target = tightTable }, { target = tightOther } }
	local packHub = hubGate({ looseTable, tightTable })
	forgetLater(loose, tight, looseTable, tightTable, tightOther, packHub)
	assert(Database.attach(looseTable):try("CREATE TABLE lp (id INTEGER PRIMARY KEY)"))
	assert(Database.attach(tightTable):try("CREATE TABLE tp (id INTEGER PRIMARY KEY)"))
	tightTable.Compress = true
	local okNoPack, eNoPack = pcall(function()
		Database.setPack(nil)
		Database.forget(loose)
		Database.forget(tight)
		local hubDb = Database.attach(packHub)
		local o1 = hubDb:try("SELECT count(*) FROM lp")
		local o2, e2 = hubDb:try("SELECT count(*) FROM tp")
		check(
			"without lib_pack, a plain table of the database still answers",
			o1 == true and o2 == false and has(e2, "need the lib_pack mod"),
			{ o1, o2, e2 }
		)
		local p1 = { due = 0, wait = 1, loading = false, listed = false }
		local p2 = table.clone(p1)
		Gates.pollTable(tightOther, p2, 5)
		Gates.pollTable(looseTable, p1, 5)
		check(
			"and every gate of a compressed table says why",
			has(tightOther.Error, "Compress needs the lib_pack mod") and looseTable.Error == "",
			Test.show({ tightOther.Error, looseTable.Error })
		)
	end)
	Database.setPack(if hadPack then packApi else nil)
	check("the checks without lib_pack ran", okNoPack, tostring(eNoPack))

	-- the run count -------------------------------------------------------------------------
	local w0 = Gates.waiting()
	local r = Test.stand({ SQL = "SELECT 1" })
	Gates.runGate(r, "query_simple")
	Gates.runGate(r, "query_simple")
	Gates.runGate(r, "query_simple")
	check("a run a newer pulse replaced no longer counts", Gates.waiting() == w0 + 1, {
		before = w0,
		after = Gates.waiting(),
	})

	-- per-owner caps ------------------------------------------------------------------------
	local free = Test.stand({})
	check(
		"an owner may have 256 SQL Table and 64 SQL Database gates polled",
		Gates.capOf("table", free) == 256 and Gates.capOf("hub", free) == 64,
		{ Gates.capOf("table", free), Gates.capOf("hub", free) }
	)

	local owner = "sql test owner"
	local placed = {}
	for _ = 1, 256 do
		local g = Test.stand({})
		if Gates.place("table", g, { owner = owner }) then
			table.insert(placed, g)
		end
	end
	local again = Gates.place("table", placed[1], { owner = owner })
	local extra = Test.stand({ Ready = true, RowCount = 5 })
	local got = Gates.place("table", extra, { owner = owner })
	check(
		"the 257th SQL Table gate of an owner is held back",
		#placed == 256 and again and not got,
		#placed
	)
	check(
		"with outputs that say so",
		has(extra.Error, "too many SQL Table gates:\nthe outputs of at most 256")
			and extra.Ready == false
			and extra.RowCount == 0
			and extra.Table == extra,
		extra.Error
	)
	for _, g in placed do
		Gates.release("table", g)
		Gates.release("table", g)
	end
	check(
		"a released gate makes room, once however often it is released",
		Gates.place("table", extra, { owner = owner }),
		extra.Error
	)
	Gates.release("table", extra)
	local hubsPlaced = {}
	for _ = 1, 64 do
		local g = Test.stand({})
		if Gates.place("hub", g, { owner = owner }) then
			table.insert(hubsPlaced, g)
		end
	end
	local extraHub = Test.stand({ TableCount = 3 })
	got = Gates.place("hub", extraHub, { owner = owner })
	check(
		"the 65th SQL Database gate is held back",
		#hubsPlaced == 64
			and not got
			and has(extraHub.Error, "too many SQL Database gates:\nthe outputs of at most 64")
			and extraHub.TableCount == 0
			and extraHub.Database == extraHub,
		extraHub.Error
	)
	for _, g in hubsPlaced do
		Gates.release("hub", g)
	end

	-- SQL Trigger gates past their owner's cap, and one that gets room again
	local real = Gates.swapHelpers(ownerHelpers(function()
		return true
	end))
	local okTriggers, eTriggers = pcall(function()
		local hub = Test.stand({ alive = true, type = { name = "sql:database" } })
		check(
			"an owner may have 256 SQL Trigger gates, and PUBLIC 64 while limits apply",
			Gates.capOf("trigger", free, 5) == 256 and Gates.capOf("trigger", free, 0) == 64
		)
		local function triggerGate(gateOwner)
			return (
				Test.stand({
					fakeOwner = gateOwner,
					alive = true,
					Database = hub,
					Table = "",
					Statement = "",
					Columns = "",
					OnInsert = true,
				})
			)
		end
		local many = {}
		for i = 1, 256 do
			many[i] = triggerGate(77)
			Gates.attachTrigger(many[i])
		end
		check(
			"256 of one owner work",
			many[256].Error == "Table is empty:\nwrite the name of the table to watch in it",
			many[256].Error
		)
		local held = triggerGate(77)
		Gates.attachTrigger(held)
		local tooMany = "This owner has too many SQL Trigger gates:\nat most 256 of them work"
		check("the next one is held back", Gates.isHeld(held) and held.Error == tooMany, held.Error)
		local two = { triggerGate(81), triggerGate(81), triggerGate(81), triggerGate(82) }
		for _, g in two do
			Gates.attachTrigger(g)
		end
		local turns = Gates.inTurns({ two[1], two[2], two[3], two[4] })
		check(
			"gates with changes go one of each owner in turn",
			turns[1] == two[1] and turns[2] == two[4] and turns[3] == two[2] and turns[4] == two[3]
		)
		for _, g in two do
			g.alive = false
			Gates.dropTrigger(g)
		end
		local moved = triggerGate(78)
		Gates.attachTrigger(moved)
		check("another owner's isn't", not Gates.isHeld(moved))
		moved.fakeOwner = 77
		Gates.attachTrigger(moved)
		check("one given to that owner is held back too", moved.Error == tooMany, moved.Error)
		Gates.dropTrigger(many[1])
		many[1].alive = false
		for _ = 1, 20 do
			local a, b = Gates.sweepStep()
			if a == 0 and b == 0 then
				break
			end
		end
		check(
			"one that goes makes room for one",
			Gates.isHeld(held) ~= Gates.isHeld(moved),
			{ held.Error, moved.Error }
		)
		for _, g in many do
			g.alive = false
			Gates.dropTrigger(g)
		end
		for _, g in { held, moved } do
			g.alive = false
			Gates.dropTrigger(g)
		end
	end)
	Gates.swapHelpers(real)
	check("the SQL Trigger checks ran", okTriggers, tostring(eTriggers))

	-- the owner of now counts, and PUBLIC counts as one restricted owner while limits apply
	local enforced = true
	local was = Gates.swapHelpers(ownerHelpers(function()
		return enforced
	end))
	local okOwners, eOwners = pcall(function()
		check(
			"PUBLIC gets the restricted caps while limits apply",
			Gates.capOf("table", free, 0) == 64
				and Gates.capOf("hub", free, 0) == 16
				and Gates.capOf("table", free, 5) == 256,
			{ Gates.capOf("table", free, 0), Gates.capOf("hub", free, 0) }
		)
		local publicGate = Test.stand({ fakeOwner = 0 })
		check(
			"and so does a PUBLIC gate whose owner isn't given as an index",
			Gates.capOf("table", publicGate) == 64
				and Gates.capOf("table", publicGate, "unreadable") == 64
				and Gates.capOf("hub", publicGate, "unreadable") == 16,
			{
				Gates.capOf("table", publicGate),
				Gates.capOf("table", publicGate, "unreadable"),
				Gates.capOf("hub", publicGate, "unreadable"),
			}
		)
		enforced = false
		check("and the others when they don't", Gates.capOf("table", free, 0) == 256)
		enforced = true
		local public = {}
		for _ = 1, 64 do
			local g = Test.stand({ fakeOwner = 0 })
			if Gates.place("table", g, { owner = 0 }) then
				table.insert(public, g)
			end
		end
		local more = Test.stand({ fakeOwner = 0 })
		-- PUBLIC gates placed in the world count too
		check(
			"the 65th PUBLIC SQL Table gate is held back",
			#public >= 1 and #public <= 64 and not Gates.place("table", more, { owner = 0 }),
			#public
		)
		-- a gate given to an owner without room is held back at its next poll
		local mine = Test.stand({ fakeOwner = 41 })
		local rec = { owner = 41 }
		Gates.place("table", mine, rec)
		check("a gate whose owner didn't change stays", Gates.recount("table", mine, rec))
		mine.fakeOwner = 0
		check(
			"a gate given to PUBLIC when it is full is held back",
			not Gates.recount("table", mine, rec)
				and rec.owner == 0
				and has(mine.Error, "too many SQL Table gates:\nthe outputs of at most 64"),
			mine.Error
		)
		Gates.release("table", public[1])
		mine.Error = ""
		mine.fakeOwner = 41
		check(
			"and counts for its owner of now when it moves again",
			Gates.recount("table", mine, rec) and rec.owner == 41,
			mine.Error
		)
		-- a gate attached again when its owner of now has no room stops being polled
		Gates.release("table", mine)
		table.insert(public, more)
		assert(Gates.place("table", more, { owner = 0 }))
		local again = Test.stand({ fakeOwner = 41, alive = true, Storage = nil })
		Gates.attachTable(again)
		local polledFirst = Gates.isPolled(again)
		again.fakeOwner = 0
		Gates.attachTable(again)
		check(
			"a gate attached again past its owner's cap is held back, not polled",
			polledFirst and not Gates.isPolled(again) and Gates.isHeld(again),
			{ polledFirst, Gates.isPolled(again), Gates.isHeld(again) }
		)
		again.alive = false
		for _, g in public do
			Gates.release("table", g)
		end
		Gates.release("table", again)
	end)
	Gates.swapHelpers(was)
	check("the owner checks ran", okOwners, tostring(eOwners))

	-- removed gates and held gates are looked at a bounded number a tick
	local fillers, lots = {}, {}
	for _ = 1, 256 do
		local g = Test.stand({ alive = true })
		assert(Gates.place("table", g, { owner = "sql sweep owner" }))
		table.insert(fillers, g)
	end
	for _ = 1, 600 do
		local g = Test.stand({ alive = true })
		Gates.place("table", g, { owner = "sql sweep owner" })
		table.insert(lots, g)
	end
	for _, g in lots do
		g.alive = false
	end
	local sweepLeft, admitLeft = Gates.sweepStep()
	check(
		"one tick looks at a bounded number of gates",
		sweepLeft >= 600 - Gates.SWEEP_STEP and admitLeft >= 600 - Gates.SWEEP_STEP,
		{ sweepLeft, admitLeft }
	)
	for _ = 1, 20 do
		sweepLeft, admitLeft = Gates.sweepStep()
		if sweepLeft == 0 and admitLeft == 0 then
			break
		end
	end
	local stillHeld = 0
	for _, g in lots do
		if Gates.isHeld(g) then
			stillHeld += 1
		end
	end
	check(
		"and the later ticks drop the removed ones",
		sweepLeft == 0 and admitLeft == 0 and stillHeld == 0,
		{ sweepLeft, admitLeft, stillHeld }
	)
	for _, g in fillers do
		Gates.release("table", g)
	end

	-- SQL Count Rows ------------------------------------------------------------------------
	local counted = var()
	local countTable = tableGate(counted)
	forgetLater(counted, countTable)
	local cdb = Database.attach(counted)
	assert(cdb:try("CREATE TABLE p (id INTEGER PRIMARY KEY, v TEXT)"))
	assert(cdb:try("INSERT INTO p (v) VALUES ('a'), ('b'), ('c')"))
	local function countRows(where)
		local job = { tbl = countTable, where = where }
		local opts = { maxTime = 50, started = os.clock(), oneStatement = true }
		local ok, values, err, _, position = pcall(Gates.GATES.count_rows.run, job, opts)
		return ok, values, err, position
	end
	local ok, values, err = countRows("id > 1")
	check(
		"SQL Count Rows counts",
		ok and type(values) == "table" and values.Count == 2,
		{ ok, values, err }
	)
	ok, values, err = countRows("1 LIMIT 0")
	check(
		"a Where with LIMIT fails with a reason",
		ok and values == false and has(err, "Where must be a condition alone"),
		{ ok, values, err }
	)
	ok, values, err = countRows("1 GROUP BY v")
	check(
		"and one with GROUP BY",
		ok and values == false and has(err, "Where must be a condition alone"),
		{ ok, values, err }
	)
	-- these give one number, which isn't the count of rows that match
	for _, where in { "id > 0 GROUP BY id HAVING id = 2", "0 UNION SELECT 5 EXCEPT SELECT 0" } do
		ok, values, err = countRows(where)
		check(
			"and one that gives a single number that isn't the count: " .. where,
			ok and values == false and has(err, "Where must be a condition alone"),
			{ ok, values, err }
		)
	end
	ok, values, err = countRows("id > 1 ORDER BY 1")
	check("ORDER BY after it is fine", ok and type(values) == "table" and values.Count == 2, {
		ok,
		values,
		err,
	})

	-- Error Position there is the place in Where, not in the statement the gate makes
	local position
	for _, case in
		{
			{ "nope = 1", "no such column: nope", 0 },
			{ "v = 'é日😀' AND nope = 1", "no such column: nope", 14 },
			{ "id > 1 AND", "incomplete input", 10 },
			{ "id > 1; SELECT 1", "one statement at a time", nil },
		}
	do
		ok, values, err, position = countRows(case[1])
		check(
			"where the error is in Where: " .. case[1],
			ok and values == false and has(err, case[2]) and position == case[3],
			{ ok, values, err, position }
		)
	end
	cdb:try("DROP TABLE p")
	ok, values, err, position = countRows("id > 1")
	check("and none for a missing table", ok and values == false and position == nil, {
		ok,
		values,
		err,
		position,
	})
	assert(cdb:try("CREATE TABLE p (id INTEGER PRIMARY KEY, v TEXT)"))

	-- results checked before the changes are kept ---------------------------------------------
	local mem = Database.memory()
	assert(mem:try("CREATE TABLE p (id INTEGER PRIMARY KEY, v TEXT)"))
	ok, err = mem:try("INSERT INTO p (v) VALUES ('a') RETURNING v", nil, {
		checkResult = function(res)
			return if res.data[1][1] == "a" then "not this one" else nil
		end,
	})
	check(
		"checkResult refusing a result keeps none of its changes",
		not ok and has(err, "not this one") and countOf(mem) == 0,
		err
	)
	ok = mem:try("INSERT INTO p (v) VALUES ('b') RETURNING v", nil, {
		checkResult = function()
			return nil
		end,
	})
	check("and accepting one keeps them", ok and countOf(mem) == 1)

	local returned = var()
	local retTable = tableGate(returned)
	local hub = hubGate({ retTable })
	forgetLater(returned, retTable, hub)
	assert(Database.attach(retTable):try("CREATE TABLE p (id INTEGER PRIMARY KEY, v TEXT)"))
	local job = {
		hub = hub,
		sql = "INSERT INTO p (v) VALUES ('fine') RETURNING v, ?",
		params = { "\255" },
		gate = Gates.GATES.query_one,
		info = Gates.INFO.query_one,
	}
	local ran, res, why = pcall(
		Gates.GATES.query_one.run,
		job,
		{ maxTime = 50, started = os.clock(), oneStatement = true }
	)
	local ran0, res0, why0 = ran, res, why
	-- a Row wired to the table's own storage by the time the run comes, with no result rows
	local rowJob = {
		hub = hub,
		sql = "INSERT INTO p (v) VALUES ('fine')",
		row = returned,
		gate = Gates.GATES.query_one_advanced,
		info = Gates.INFO.query_one_advanced,
	}
	local rowBefore = table.clone(returned.value)
	local rowRan, rowRes, rowWhy = pcall(
		Gates.GATES.query_one_advanced.run,
		rowJob,
		{ maxTime = 50, started = os.clock(), oneStatement = true }
	)
	check(
		"a statement without result rows whose Row holds the table changes nothing",
		rowRan
			and rowRes == false
			and has(rowWhy, "Row is wired to the storage of a table")
			and Test.eq(returned.value, rowBefore),
		{ rowRan, rowRes, rowWhy }
	)
	ran, res, why = ran0, res0, why0
	check(
		"a RETURNING value a gate can't write changes nothing",
		ran
			and res == false
			and has(why, "can't hold the result")
			and countOf(Database.attach(retTable)) == 0,
		{ ran, res, why }
	)

	-- a run's outputs are checked once: before its changes are kept when it made any
	local realHelpers = require("@lib_helpers/server/api")
	local looked = {}
	local wasHelpers = Gates.swapHelpers(setmetatable({
		isFieldText = function(text)
			looked[text] = (looked[text] or 0) + 1
			return realHelpers.isFieldText(text)
		end,
	}, { __index = realHelpers }))
	local finished, failedWith = nil, nil
	local onceJob = {
		c = (Test.stand({})),
		hub = hub,
		sql = "INSERT INTO p (v) VALUES ('checked once') RETURNING v",
		params = {},
		gate = Gates.GATES.query_one,
		info = Gates.INFO.query_one,
		run = {
			finish = function(_, values)
				finished = values
			end,
			fail = function(_, e)
				failedWith = e
			end,
		},
	}
	local okOnce, eOnce = pcall(Gates.runJob, onceJob, 50)
	Gates.swapHelpers(wasHelpers)
	local most = 0
	for _, n in looked do
		most = math.max(most, n)
	end
	check(
		"a query gate's result text is checked once",
		okOnce
			and finished ~= nil
			and finished.Value1 == "checked once"
			and looked["checked once"] == 1
			and most == 1,
		{ okOnce, eOnce, failedWith, Test.show(looked) }
	)

	-- the look for removed SQL Table gates is billed to each gate's owner
	local billed = {}
	local wasShare = Gates.swapShare({
		spend = function(_, _, owner)
			if owner ~= nil then
				billed[owner] = (billed[owner] or 0) + 1
			end
		end,
		left = function()
			return math.huge
		end,
		release = function() end,
	})
	wasHelpers = Gates.swapHelpers(ownerHelpers(function()
		return false
	end))
	local okSweep, eSweep = pcall(function()
		local goneGates = {}
		for _ = 1, 4 do
			local mv = var()
			local g = tableGate(mv, { fakeOwner = 4242 })
			mv.outputWires = { { target = g } }
			Gates.attachTable(g)
			table.insert(goneGates, g)
		end
		for _, g in goneGates do
			assert(Gates.isPolled(g), "a table gate wasn't polled")
		end
		table.clear(billed)
		for _, g in goneGates do
			g.alive = false
		end
		for _ = 1, 40 do
			local sweepLeft, admitLeft = Gates.sweepStep()
			if sweepLeft == 0 and admitLeft == 0 then
				break
			end
		end
		for _, g in goneGates do
			assert(not Gates.isPolled(g), "a removed table gate is still polled")
		end
	end)
	Gates.swapHelpers(wasHelpers)
	Gates.swapShare(wasShare)
	check(
		"the look for removed gates is billed to their owner",
		okSweep and (billed[4242] or 0) >= 4,
		{ tostring(eSweep), Test.show(billed) }
	)

	-- text a storage can't keep ---------------------------------------------------------------
	local function fields(pages: number)
		local data = { Header = "" }
		for i = 1, pages do
			data["Page" .. i] = ""
		end
		return data
	end
	local pageData = fields(124)
	local pageDb = Database.open({ storage = Database.pageStorage(pageData, 124) })
	assert(pageDb:try("CREATE TABLE p (id INTEGER PRIMARY KEY, v TEXT)"))
	assert(pageDb:try("INSERT INTO p (v) VALUES ('kept')"))
	local pageBefore = table.clone(pageData)
	ok, err = pageDb:try("INSERT INTO p (v) VALUES (?)", { "bad \255 text" })
	check(
		"a row with text that isn't UTF-8 isn't written to a SQL Table Storage brick",
		not ok and has(err, "text that isn't UTF-8") and Test.eq(pageData, pageBefore),
		err
	)
	ok = pageDb:try("UPDATE p SET v = ? || v", { "\0" })
	local back = result(pageDb, "SELECT v FROM p")
	check(
		"a NUL character is kept, written escaped",
		ok and back and back.data[1][1] == "\0kept" and not string.find(pageData.Page1, "%z"),
		Test.show(back and back.data)
	)
	local mapText = var()
	forgetLater(mapText)
	local mapDb = Database.attach(mapText)
	assert(mapDb:try("CREATE TABLE p (id INTEGER PRIMARY KEY, v TEXT)"))
	local mapBefore = table.clone(mapText.value)
	ok, err = mapDb:try("INSERT INTO p (v) VALUES (?)", { "bad \255 text" })
	check(
		"nor to a Map Var",
		not ok and has(err, "text that isn't UTF-8") and Test.eq(mapText.value, mapBefore),
		err
	)
	ok = mapDb:try("INSERT INTO p (v) VALUES (?)", { "caf\u{E9} \u{1F600}" })
	check("UTF-8 text is", ok)
	local memDb = Database.memory()
	assert(memDb:try("CREATE TABLE p (id INTEGER PRIMARY KEY, v TEXT)"))
	ok = memDb:try("INSERT INTO p (v) VALUES (?)", { "bad \255 text" })
	check("an in-memory table keeps any text", ok)

	-- page keys ---------------------------------------------------------------------------------
	local keyed = var()
	forgetLater(keyed)
	local kdb = Database.attach(keyed)
	assert(kdb:try("CREATE TABLE p (id INTEGER PRIMARY KEY, v TEXT)"))
	assert(kdb:try("INSERT INTO p (v) VALUES ('one')"))
	local huge = integer.fromstring("9007199254740993")
	local value = keyed.value
	value[huge] = "not a page"
	keyed.value = value
	ok = kdb:try("INSERT INTO p (v) VALUES (?)", { string.rep("y", 7000) })
	assert(kdb:try("INSERT INTO p (v) VALUES (?)", { string.rep("z", 7000) }))
	local kept, biggest = false, 0
	for k, v in keyed.value do
		if typeof(k) == "integer" and k == huge then
			kept = v == "not a page"
		else
			local key = if typeof(k) == "integer" then integer.tonumber(k) else k
			if key < 2 ^ 53 then
				biggest = math.max(biggest, key)
			end
		end
	end
	check("a key past 2^53 is left as it is", ok and kept, Test.show(keyed.value))
	check("and new pages take small keys", biggest <= 4096, biggest)

	local far = var()
	forgetLater(far)
	local fdb = Database.attach(far)
	assert(fdb:try("CREATE TABLE p (id INTEGER PRIMARY KEY, v TEXT)"))
	assert(fdb:try("INSERT INTO p (v) VALUES ('one')"))
	-- the page moves to key 5000, as after many pages emptied and new ones came
	local moved = {}
	for k, v in far.value do
		local key = if typeof(k) == "integer" then integer.tonumber(k) else k
		moved[if key == 0 then 0 else 5000] = v
	end
	far.value = moved
	ok = fdb:try("INSERT INTO p (v) VALUES (?)", { string.rep("y", 7000) })
		and fdb:try("INSERT INTO p (v) VALUES (?)", { string.rep("z", 7000) })
	local keys = {}
	for k in far.value do
		table.insert(keys, if typeof(k) == "integer" then integer.tonumber(k) else k)
	end
	table.sort(keys)
	check(
		"past 4,096 a new page takes the first free key",
		ok and #keys >= 3 and keys[#keys - 1] <= 4096 and keys[#keys] == 5000 and countOf(fdb) == 3,
		Test.show(keys)
	)

	-- a row id on two pages --------------------------------------------------------------------
	-- the page text of a table p holding one row, (1, v)
	local function onePage(v: string)
		local s = var()
		local d = Database.attach(s)
		assert(d:try("CREATE TABLE p (id INTEGER PRIMARY KEY, v TEXT)"))
		assert(d:try("INSERT INTO p (id, v) VALUES (1, ?)", { v }))
		local header, page
		for k, x in s.value do
			if (if typeof(k) == "integer" then integer.tonumber(k) else k) == 0 then
				header = x
			else
				page = x
			end
		end
		Database.forget(s)
		return header, page
	end
	local header, pageA = onePage("a")
	local _, pageB = onePage("b")
	local twice = var({ [integer.create(0)] = header, [integer.create(2)] = pageA })
	forgetLater(twice)
	local tdb = Database.attach(twice)
	local first = result(tdb, "SELECT v FROM p WHERE id = 1")
	twice.value = {
		[integer.create(0)] = header,
		[integer.create(1)] = pageB,
		[integer.create(2)] = pageA,
	}
	local after = result(tdb, "SELECT v FROM p WHERE id = 1")
	local fresh = var(table.clone(twice.value))
	forgetLater(fresh)
	local whole = result(Database.attach(fresh), "SELECT v FROM p WHERE id = 1")
	check(
		"a row on two pages reads the same after an outside change as when read whole",
		first
			and first.data[1][1] == "a"
			and after
			and whole
			and after.data[1][1] == whole.data[1][1],
		{ after and after.data[1] and after.data[1][1], whole and whole.data[1][1] }
	)

	-- the time limit while compressing ----------------------------------------------------------
	local okPack = pcall(require, "@lib_pack/server/api")
	if okPack and Database.hasPack() then
		local big = fields(124)
		local plainDb =
			Database.open({ storage = Database.pageStorage(big, 124), compress = false })
		assert(plainDb:try("CREATE TABLE p (id INTEGER PRIMARY KEY, v TEXT)"))
		assert(
			plainDb:try(
				"WITH RECURSIVE c(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM c WHERE n < 3000) "
					.. "INSERT INTO p (v) SELECT n || ' ' || hex(n * 7919) || ? FROM c",
				{ string.rep("abcdefghij", 20) },
				{ maxTime = math.huge }
			)
		)
		local function forms()
			local packed, plainPages = 0, 0
			for k, v in big do
				if string.match(tostring(k), "^Page%d+$") and v ~= "" then
					if string.sub(v, 1, 2) == "~z" then
						packed += 1
					else
						plainPages += 1
					end
				end
			end
			return packed, plainPages
		end
		-- what the rows hold, in short: 3,000 rows are too much text for one value
		local SUMMARY =
			"SELECT count(*), sum(length(v)), min(v), max(v), sum(id * length(v)) FROM p"
		local function summary(db)
			local r = result(db, SUMMARY)
			return if r then Test.show(r.data[1]) else nil
		end
		local want = summary(plainDb)
		local _, plainStart = forms()
		local packDb = Database.open({ storage = Database.pageStorage(big, 124), compress = true })
		local t0 = os.clock()
		ok, err = packDb:try("UPDATE p SET v = v WHERE id = 1", nil, { maxTime = 2 })
		local ms = (os.clock() - t0) * 1000
		local packedNow, plainNow = forms()
		check(
			"switching a big table to compressed stops at the time limit",
			ok and ms < 40 and packedNow > 0 and plainNow > 0,
			Test.show({ ms = ms, err = tostring(err), packed = packedNow, plain = plainNow })
		)
		check("its header says it is compressed at once", string.sub(big.Header, 1, 4) == "db2 ")
		local writes = 1
		-- however long a statement may take, a write rewrites only a few milliseconds of pages
		local before = select(2, forms())
		t0 = os.clock()
		assert(packDb:try("UPDATE p SET v = v WHERE id = 2", nil, { maxTime = 5000 }))
		ms = (os.clock() - t0) * 1000
		writes += 1
		packedNow, plainNow = forms()
		check(
			"a write with a long time limit rewrites only some of the other pages",
			before > 8 and plainNow > 0 and plainNow < before and ms < 40,
			Test.show({ ms = ms, before = before, plain = plainNow, start = plainStart })
		)
		while plainNow > 0 and writes < 200 do
			assert(packDb:try("UPDATE p SET v = v WHERE id = 2", nil, { maxTime = 2 }))
			writes += 1
			packedNow, plainNow = forms()
		end
		local got = summary(packDb)
		check(
			"and later writes compress the rest",
			plainNow == 0 and writes > 1 and want ~= nil and got == want,
			Test.show({ writes = writes, plain = plainNow, start = plainStart, got = got ~= nil })
		)
		local backDb = Database.open({ storage = Database.pageStorage(big, 124), compress = false })
		writes = 0
		repeat
			assert(backDb:try("UPDATE p SET v = v WHERE id = 3", nil, { maxTime = 2 }))
			writes += 1
			packedNow = forms()
		until packedNow == 0 or writes >= 200
		got = summary(backDb)
		check(
			"switching back ends with a plain header",
			packedNow == 0 and string.sub(big.Header, 1, 4) == "db1 " and got == want,
			Test.show({ writes = writes, tag = string.sub(big.Header, 1, 3), packed = packedNow })
		)
	end

	for _, x in made do
		Database.forget(x)
	end

	-- SQL Execute, through the gate runner and the queue -----------------------------------
	if not spawn then
		return
	end
	spawn(function()
		local store = var()
		local exTable = tableGate(store, { TableName = "ex" })
		store.outputWires = { { target = exTable } }
		local exHub = hubGate({ exTable })
		local ran = {}
		-- runs sql on a stand-in SQL Execute gate with the given Param values and waits for
		-- its Exec Out; outputs it never sets stay as they were, -1 or nil
		local function execute(sql: string, ...: string)
			local fields = {
				alive = true,
				Database = exHub,
				SQL = sql,
				Error = "",
				Failed = false,
				ExecOut = false,
				Changes = -1,
				LastInsertId = -1,
				ErrorPosition = 99,
			}
			for i, v in { ... } do
				fields["Param" .. i] = v
			end
			local g, n = Test.stand(fields)
			table.insert(ran, g)
			Gates.runGate(g, "execute")
			for _ = 1, 300 do
				if n.exec > 0 then
					break
				end
				task.wait()
			end
			return g, n.exec, fields
		end
		local function worked(g, execs: number): boolean
			return execs == 1 and g.Failed == false and g.Error == "" and g.ErrorPosition == -1
		end
		local function rows(): number?
			local r = result(Database.attach(exHub), "SELECT count(*) FROM ex")
			return if r then integer.tonumber(r.data[1][1]) else nil
		end

		local g, execs =
			execute("CREATE TABLE ex (id INTEGER PRIMARY KEY, name TEXT, points INTEGER)")
		check(
			"SQL Execute runs CREATE TABLE",
			worked(g, execs) and g.Changes == 0 and rows() == 0 and exTable.TableName == "ex",
			{ g.Error, execs, g.Changes }
		)
		g, execs = execute(
			"INSERT INTO ex (name, points) VALUES (?, ?), (?, ?)",
			"ExamplePlayer",
			"10",
			"ExampleOther",
			"4"
		)
		local typed = result(Database.attach(exHub), "SELECT typeof(points) FROM ex WHERE id = 1")
		check(
			"SQL Execute runs INSERT with params: Changes and Last Insert Id",
			worked(g, execs)
				and g.Changes == 2
				and g.LastInsertId == 2
				and rows() == 2
				and typed
				and typed.data[1][1] == "integer",
			{ g.Error, execs, g.Changes, g.LastInsertId }
		)
		g, execs = execute("UPDATE ex SET points = points + 1 WHERE points >= ?", "1")
		check(
			"SQL Execute runs UPDATE",
			worked(g, execs) and g.Changes == 2,
			{ g.Error, execs, g.Changes }
		)
		g, execs = execute("INSERT INTO ex (name, points) SELECT name || '2', points FROM ex")
		check(
			"and a read inside a write",
			worked(g, execs) and g.Changes == 2 and g.LastInsertId == 4 and rows() == 4,
			{ g.Error, execs, g.Changes, g.LastInsertId }
		)
		g, execs = execute("DELETE FROM ex WHERE name = ?", "ExampleOther")
		check(
			"SQL Execute runs DELETE",
			worked(g, execs) and g.Changes == 1 and rows() == 3,
			{ g.Error, execs, g.Changes }
		)

		g, execs = execute("INSERT INTO nowhere (name) VALUES ('x')")
		check(
			"a failing statement sets Failed and Error and still fires Exec Out",
			execs == 1
				and g.Failed == true
				and has(g.Error, "no such table")
				and g.ErrorPosition == 12
				and g.Changes == -1
				and g.LastInsertId == -1,
			{ g.Error, execs, g.Failed, g.Changes, g.ErrorPosition }
		)
		g, execs = execute("UPDATE ex SET name = 'é日😀', nope = 1")
		check(
			"Error Position counts characters, not bytes",
			execs == 1 and has(g.Error, "no such column: nope") and g.ErrorPosition == 28,
			{ g.Error, execs, g.ErrorPosition }
		)
		g, execs = execute("INSERT INTO ex (id, name) VALUES (1, 'a')")
		check(
			"and is -1 for an error with no place",
			execs == 1 and has(g.Error, "UNIQUE constraint failed") and g.ErrorPosition == -1,
			{ g.Error, execs, g.ErrorPosition }
		)
		g, execs = execute("INSERT INTO ex (name) VALUES ('a'); INSERT INTO ex (name) VALUES ('b')")
		check(
			"SQL Execute refuses two statements",
			execs == 1
				and g.Failed == true
				and has(g.Error, "one statement at a time")
				and g.ErrorPosition == -1
				and rows() == 3,
			{ g.Error, execs, rows() }
		)
		g, execs = execute("BEGIN")
		check(
			"and BEGIN",
			execs == 1 and g.Failed == true and has(g.Error, "don't run in logic gates"),
			{ g.Error, execs }
		)

		local fields
		g, execs, fields = execute("SELECT name, points FROM ex ORDER BY id")
		check(
			"a SELECT runs with no result outputs",
			worked(g, execs)
				and g.Changes == 0
				and fields.RowCount == nil
				and fields.Value == nil
				and fields.Value1 == nil,
			{ g.Error, execs, g.Changes, Test.show(fields) }
		)
		g, execs, fields =
			execute("UPDATE ex SET points = 0 WHERE id = ? RETURNING name || ?", "1", "\255")
		check(
			"and RETURNING rows are dropped, text no output could hold included",
			worked(g, execs) and g.Changes == 1 and fields.Value == nil,
			{ g.Error, execs, g.Changes }
		)

		for _, x in ran do
			x.alive = false
		end
		for _, x in { store, exTable, exHub } do
			Database.forget(x)
		end
	end)
end
