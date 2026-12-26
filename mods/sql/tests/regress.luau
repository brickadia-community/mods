-- Hand-written regression checks for the engine that need storage access or timing. The
-- checks that need Map Var bricks are here; the rest, on in-memory storages, are in
-- server/tests/regress.luau, which Helpers.test("sql") also runs.
local NULL = Database.NULL
local function want(id)
	return SECTIONS == nil or table.find(SECTIONS, id) ~= nil
end
local tally = Test.checks(math.huge)
local check = tally.check

-- 1. Outside writes that move a UNIQUE value between pages lose no row
if want("1") then
	local mb = place("B_1x1_Gate_Variable_Map", 0, 3000)
	local mv = compOf(mb, "MapVar")
	mv.value = {}
	local db = Database.open({ storage = mv })
	assert(db:try("CREATE TABLE u (id INTEGER PRIMARY KEY, name TEXT UNIQUE)"))
	assert(db:try("INSERT INTO u (id, name) VALUES (1, 'b'), (2, 'a')"))
	local raw = mv.value
	local header
	for k, v in raw do
		if integer.tonumber(k) == 0 then
			header = v
		end
	end
	-- row 1 on page 1, row 2 on page 2, then a bad line and a good one on page 3
	mv.value = { [0] = header, [1] = "1,,sb", [2] = "2,,sa", [3] = "3,,zzz\n4,,sd" }
	local ok, r = db:try("SELECT id, name FROM u ORDER BY id")
	check("1 setup reads 3 rows", ok and #r.data == 3, tostring(ok and #r.data))
	-- an outside write: id 2 becomes 'c', then id 1 becomes 'a'
	mv.value = { [0] = header, [1] = "1,,sa", [2] = "2,,sc", [3] = "3,,zzz\n4,,sd" }
	ok, r = db:try("SELECT id, name FROM u ORDER BY id")
	local got = {}
	for _, row in (ok and r.data or {}) do
		table.insert(got, tostring(row[1]) .. "=" .. tostring(row[2]))
	end
	check(
		"1 both rows after the outside write",
		table.concat(got, " ") == "1=a 2=c 4=d",
		table.concat(got, " ")
	)
	local info = Database.inspect(mv)
	check("1 one unreadable row counted", info.corrupt == 1, tostring(info.corrupt))
	assert(db:try("UPDATE u SET name = 'e' WHERE id = 4"))
	assert(db:try("INSERT INTO u (name) VALUES ('f')"))
	local pages = {}
	for k, v in mv.value do
		pages[integer.tonumber(k)] = v
	end
	check(
		"1 rows 1 and 2 still stored",
		pages[1] == "1,,sa" and pages[2] == "2,,sc",
		tostring(pages[1]) .. " / " .. tostring(pages[2])
	)
	check(
		"1 unreadable line kept on rewrite",
		pages[3] ~= nil
			and string.find(pages[3], "3,,zzz", 1, true) ~= nil
			and string.find(pages[3], "4,,se", 1, true) ~= nil,
		tostring(pages[3])
	)
	-- a fresh state (another mod's Lua state) reads the same rows
	local other = Database.open({ storage = Database.mapStorage(mv) })
	local s = Database.stateFor(other.provider.slots()[1].storage)
	local ok2, r2 = other:try("SELECT count(*) FROM u")
	check(
		"1 fresh reader sees 4 rows",
		ok2 and r2.data[1][1] == integer.create(4),
		tostring(ok2 and r2.data[1][1])
	)
	-- many outside changes in a row, against a second state's view
	local swapped, firstBad = 0, nil
	for round = 1, 20 do
		local a, b =
			if round % 2 == 0 then "x" .. round else "y" .. round,
			if round % 2 == 0 then "y" .. round else "x" .. round
		mv.value =
			{ [0] = header, [1] = "1,," .. "s" .. a, [2] = "2,,s" .. b, [3] = "3,,zzz\n4,,sd" }
		local okr, rr = db:try("SELECT name FROM u WHERE id IN (1, 2) ORDER BY id")
		if okr and #rr.data == 2 and rr.data[1][1] == a and rr.data[2][1] == b then
			swapped += 1
		else
			firstBad = firstBad
				or `round {round}: {if okr then #rr.data .. " rows" else tostring(rr)}`
		end
	end
	check("1 twenty swaps read back", swapped == 20, firstBad)
	mb:Delete()
end

-- 6b. What a real Map Var does with more than 65,535 entries, and the write check
if want("6b") then
	local mb = place("B_1x1_Gate_Variable_Map", 20, 3000)
	local mv = compOf(mb, "MapVar")
	local big = {}
	for k = 0, 70000 do
		big[k] = "x"
	end
	local okw, ew = pcall(function()
		mv.value = big
	end)
	local n = 0
	for _ in mv.value do
		n += 1
	end
	say(
		"    a Map Var given 70,001 entries holds "
			.. n
			.. (if okw then "" else " (" .. tostring(ew) .. ")")
	)
	local st = Database.mapStorage(mv)
	local okv, ev = pcall(st.writeAll, st, big)
	check("6 Map Var write check notices a short write", (n == 70001) or not okv, tostring(ev))
	mb:Delete()
end

-- 14. A Map Var past the table limits is refused before it is decoded
if want("14") then
	local mb = place("B_1x1_Gate_Variable_Map", 60, 3000)
	local mv = compOf(mb, "MapVar")
	mv.value = {}
	local db = Database.attach(mv)
	assert(db:try("CREATE TABLE big (id INTEGER PRIMARY KEY, s TEXT)"))
	local all = {}
	for k, v in mv.value do
		all[integer.tonumber(k)] = v
	end
	local header = all[0]
	local text = string.rep("x", 290)
	local id = 0
	for k = 1, 2000 do
		local lines = table.create(100)
		for j = 1, 100 do
			id += 1
			lines[j] = id .. ",,s" .. text
		end
		all[k] = table.concat(lines, "\n")
	end
	mv.value = all
	local st = Database.storageFor(mv)
	local t0 = os.clock()
	local info = Database.inspect(st)
	local ms = (os.clock() - t0) * 1000
	check(
		"14 a 60 MB Map Var is too large",
		info.status == "bad"
			and string.find(tostring(info.error), "table too large", 1, true) ~= nil,
		tostring(info.error)
	)
	say(string.format("    refuse 2,000 pages of 30 KB: %.1f ms", ms))
	-- the header toggled away and back, as a Map Var Set gate could do every tick
	all[0] = "junk"
	mv.value = all
	Database.inspect(st)
	all[0] = header
	mv.value = all
	t0 = os.clock()
	local ok, e = db:try("SELECT count(*) FROM big", nil, { maxTime = 4 })
	ms = (os.clock() - t0) * 1000
	check(
		"14 a statement on it fails fast",
		not ok and ms < 40,
		string.format("%.1f ms %s", ms, tostring(e))
	)
	say(string.format("    statement after a header toggle: %.1f ms", ms))
	mb:Delete()
end

-- 22b. A SQL Table Storage brick: its fields hold the table, read back anew, compressed or not,
-- up to 4 MiB in its 511 pages
if want("22b") then
	local sb = place("sql:table_storage_gate", 120, 3000)
	local sc = compOf(sb, "sql:table_storage")
	local db = Database.attach(sc)
	assert(db:try("CREATE TABLE s (id INTEGER PRIMARY KEY, v TEXT)"))
	local text = string.rep("z", 900)
	for i = 1, 20 do
		local vals = {}
		for j = 1, 50 do
			table.insert(vals, string.format("(%d, '%s')", (i - 1) * 50 + j, text))
		end
		assert(db:try("INSERT INTO s (id, v) VALUES " .. table.concat(vals, ",")))
	end
	check(
		"22b the brick's fields hold the table",
		string.sub(sc.Header, 1, 6) == "db1 s " and string.sub(sc.Page1, 1, 2) == "1,",
		string.sub(sc.Header, 1, 20)
	)
	Database.forget(sc)
	local again = Database.attach(sc)
	local ok, r = again:try("SELECT count(*), sum(length(v)) FROM s")
	check(
		"22b and read back anew",
		ok and r.data[1][1] == integer.create(1000) and r.data[1][2] == integer.create(900000),
		tostring(ok and r.data[1][1])
	)
	if Database.hasPack() then
		local packed = Database.open({ storage = sc, compress = true })
		assert(packed:try("UPDATE s SET v = 'y' || v WHERE id = 1"))
		check(
			"22b compressed in the brick",
			string.sub(sc.Header, 1, 4) == "db2 " and string.sub(sc.Page1, 1, 2) == "~z",
			string.sub(sc.Page1, 1, 10)
		)
		Database.forget(sc)
		ok, r = Database.attach(sc):try("SELECT count(*), max(length(v)) FROM s")
		check(
			"22b and read back",
			ok and r.data[1][1] == integer.create(1000) and r.data[1][2] == integer.create(901),
			tostring(ok and r.data[1][1])
		)
		assert(
			Database.open({ storage = sc, compress = false }):try("DELETE FROM s WHERE id > 900")
		)
		check("22b and plain again", string.sub(sc.Header, 1, 4) == "db1 ", "")
	end
	-- rows of 30 KB, one a page: past the brick's own 63 pages into its hidden ones, up to
	-- the 4 MiB a table may take
	assert(db:try("DELETE FROM s"))
	local big = string.rep("w", 30000)
	local added, err = 0, nil
	for _ = 1, 150 do
		local okI, e = db:try("INSERT INTO s (v) VALUES (?)", { big })
		if not okI then
			err = e
			break
		end
		added += 1
	end
	check(
		"22b 4 MiB of 30 KB rows, then the table is full",
		added >= 135
			and added <= 140
			and string.find(tostring(err), "table too large", 1, true) ~= nil,
		added .. " " .. tostring(err)
	)
	-- the brick's own component holds pages 1 to 63, so the rest are in its hidden parts
	local hidden = 0
	for p = 2, 8 do
		local part = Content.Component.Get("sql:table_storage_" .. p)
		local pc = part and part:Get(sb)
		for n = 64, 511 do
			local ok, v = pcall(function()
				return pc["Page" .. n]
			end)
			if ok and type(v) == "string" and #v > 0 then
				hidden += 1
			end
		end
	end
	check("22b the pages past 63 are in the brick's hidden parts", hidden >= 70, tostring(hidden))
	sb:Delete()
	Database.forget(sc)
end

-- the checks on in-memory storages
require("@sql/server/tests/regress")(check, say, want)
require("@sql/server/tests/constraints")(check)
require("@sql/server/tests/keys")(check)
require("@sql/server/tests/lookups")(check)
require("@sql/server/tests/triggers")(check)

for _, n in tally.notes do
	say(n)
end
say(string.format("%d checks, %d failures", tally.passed + tally.failed, tally.failed))
return table.concat(out, "\n")
