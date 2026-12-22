--!nonstrict
-- Checks of what the corpora can't compare with SQLite: uuid(), uuid7(), and ulid() (lib_id),
-- compress() and uncompress() (lib_pack), the time 'now' and CURRENT_TIMESTAMP, defaults
-- worked out for each row, the timeZone option, how deep JSON functions nest, and the messages
-- when an optional mod isn't loaded. check(name, ok, detail) counts each check.

local Database = require("../api")
local NULL = Database.NULL

local function optional(path: string)
	local ok, api = pcall(require, path)
	return if ok then api else nil
end

return function(check: (string, any, any?) -> any)
	local Id = optional("@lib_id/server/api")
	local Pack = optional("@lib_pack/server/api")
	local DT = optional("@lib_datetime/server/api")
	local Json = optional("@json/server/api")

	-- the rows of a query as arrays, or nil and the error
	local function rows(db, sql: string, params: any?)
		local ok, r = db:try(sql, params)
		if not ok then
			return nil, tostring(r)
		end
		return r.data
	end

	-- the error of a statement that should fail, or "" when it worked
	local function errorOf(db, sql: string): string
		local ok, r = db:try(sql)
		return if ok then "" else tostring(r)
	end

	local COUNT = "WITH RECURSIVE c(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM c WHERE n < 300) "

	-- ids ------------------------------------------------------------------------------------
	if Id then
		local db = Database.memory()
		local r, e = rows(db, COUNT .. "SELECT uuid(), uuid7(), ulid() FROM c")
		check("ids made", r ~= nil and #r == 300, e)
		if r then
			local v4ok, v7ok, ulidOk = true, true, true
			local seen4, seen7, seenU = {}, {}, {}
			local n4, n7, nU = 0, 0, 0
			local sorted7, sortedU = true, true
			for i, row in r do
				local a, b, c = row[1], row[2], row[3]
				if
					type(a) ~= "string"
					or not string.find(
						a,
						"^%x%x%x%x%x%x%x%x%-%x%x%x%x%-4%x%x%x%-[89ab]%x%x%x%-%x+$"
					)
					or #a ~= 36
				then
					v4ok = false
				end
				if
					type(b) ~= "string"
					or not string.find(
						b,
						"^%x%x%x%x%x%x%x%x%-%x%x%x%x%-7%x%x%x%-[89ab]%x%x%x%-%x+$"
					)
					or #b ~= 36
				then
					v7ok = false
				end
				if
					type(c) ~= "string"
					or #c ~= 26
					or not string.find(c, "^[0-9A-HJKMNP-TV-Z]+$")
				then
					ulidOk = false
				end
				if not seen4[a] then
					seen4[a], n4 = true, n4 + 1
				end
				if not seen7[b] then
					seen7[b], n7 = true, n7 + 1
				end
				if not seenU[c] then
					seenU[c], nU = true, nU + 1
				end
				if i > 1 and not (b > r[i - 1][2]) then
					sorted7 = false
				end
				if i > 1 and not (c > r[i - 1][3]) then
					sortedU = false
				end
			end
			check("uuid() is a version 4 UUID", v4ok, tostring(r[1][1]))
			check("uuid7() is a version 7 UUID", v7ok, tostring(r[1][2]))
			check("ulid() is a ULID", ulidOk, tostring(r[1][3]))
			check(
				"ids are unique",
				n4 == 300 and n7 == 300 and nU == 300,
				n4 .. " " .. n7 .. " " .. nU
			)
			check("uuid7() and ulid() sort in the order they were made", sorted7 and sortedU, "")
			-- the time in a uuid7: its first 48 bits, Unix milliseconds
			local ms = tonumber(string.sub(string.gsub(r[1][2], "-", ""), 1, 12), 16)
			check(
				"uuid7() holds the time",
				ms ~= nil and math.abs(ms / 1000 - os.time()) < 120,
				tostring(ms)
			)
		end

		-- a correlated subquery that calls one runs again for each row
		assert(db:try("CREATE TABLE same (id INTEGER PRIMARY KEY, k TEXT)"))
		assert(db:try(COUNT .. "INSERT INTO same (k) SELECT 'x' FROM c WHERE n <= 20"))
		local m = rows(db, "SELECT count(DISTINCT (SELECT uuid() WHERE s.k = s.k)) FROM same AS s")
		check(
			"a subquery calling uuid() isn't reused",
			m and m[1][1] == integer.create(20),
			m and tostring(m[1][1])
		)

		-- a default worked out for each row, kept when the table is opened again
		local s = Database.memoryStorage()
		local ddb = Database.open({ storage = s })
		assert(ddb:try("CREATE TABLE ev (id TEXT PRIMARY KEY DEFAULT (uuid7()), n INTEGER) STRICT"))
		assert(ddb:try(COUNT .. "INSERT INTO ev (n) SELECT n FROM c WHERE n <= 50"))
		Database.forget(s)
		local again = Database.open({ storage = s })
		assert(again:try(COUNT .. "INSERT INTO ev (n) SELECT n FROM c WHERE n <= 50"))
		local d = rows(again, "SELECT count(*), count(DISTINCT id), min(id) < max(id) FROM ev")
		check(
			"DEFAULT (uuid7()) gives each row its own id",
			d
				and d[1][1] == integer.create(100)
				and d[1][2] == integer.create(100)
				and d[1][3] == integer.create(1),
			d and (tostring(d[1][1]) .. " " .. tostring(d[1][2]))
		)
		local addErr = errorOf(again, "ALTER TABLE ev ADD COLUMN u TEXT DEFAULT (uuid())")
		check(
			"ADD COLUMN with a default like uuid() fails",
			string.find(addErr, "non-constant default", 1, true) ~= nil,
			addErr
		)
		local okConst = again:try("ALTER TABLE ev ADD COLUMN w TEXT DEFAULT ('A')")
		check("ADD COLUMN with a value as written works", okConst == true, "")
	end

	-- compression ------------------------------------------------------------------------------
	if Pack then
		local db = Database.memory()
		local texts = { "", "hello", string.rep("abc ", 8000), "café 😀 ExamplePlayer" }
		local allOk = true
		for _, t in texts do
			local r = rows(db, "SELECT uncompress(compress(?)), compress(?)", { t, t })
			if not r or r[1][1] ~= t then
				allOk = false
			elseif coroutine.wrap(Pack.decompressText)(r[1][2]) ~= t then
				allOk = false
			end
		end
		check("compress() and uncompress() round trip, in lib_pack's text", allOk, "")
		local big = rows(db, "SELECT length(compress(?))", { string.rep("abc ", 8000) })
		check(
			"compress() makes repeated text shorter",
			big and integer.tonumber(big[1][1]) < 2000,
			big and tostring(big[1][1])
		)
		local n = rows(
			db,
			"SELECT compress(NULL) IS NULL, uncompress(NULL) IS NULL, uncompress('not packed!')"
		)
		check(
			"NULL gives NULL and text that isn't compressed gives NULL",
			n and n[1][1] == integer.create(1) and n[1][2] == integer.create(1) and n[1][3] == NULL,
			n and tostring(n[1][3])
		)
		local bomb = coroutine.wrap(Pack.compressText)(string.rep("a", 100000), 9, true)
		local okBomb, eBomb = db:try("SELECT uncompress(?)", { bomb })
		check(
			"uncompress() stops at the size of a text value",
			okBomb == false and string.find(tostring(eBomb), "too big", 1, true) ~= nil,
			tostring(eBomb)
		)
		-- bytes that hardly compress grow by a quarter in Z85
		local noise = {}
		local seed = 12345
		for i = 1, 30000 do
			seed = (seed * 48271) % 2147483647
			noise[i] = string.char((seed // 256) % 256)
		end
		local okNoise, eNoise = db:try("SELECT compress(?)", { table.concat(noise) })
		check(
			"compress() output past the size of a text value fails",
			okNoise == false and string.find(tostring(eNoise), "too big", 1, true) ~= nil,
			tostring(eNoise)
		)
	end

	-- 'now' -----------------------------------------------------------------------------------
	if DT then
		local db = Database.memory()
		local t0 = os.time()
		local r, e = rows(
			db,
			COUNT
				.. "SELECT count(DISTINCT datetime('now')), min(unixepoch()), "
				.. "max(unixepoch('now')), "
				.. "min(CURRENT_TIMESTAMP = datetime('now')), min(current_date = date('now')), "
				.. "min(current_time = time()), typeof(unixepoch('subsec')), "
				.. "min(julianday() = julianday('now')) FROM c"
		)
		local t1 = os.time()
		check("'now' reads", r ~= nil, e)
		if r then
			local row = r[1]
			check(
				"'now' is the same throughout a statement",
				row[1] == integer.create(1),
				tostring(row[1])
			)
			local lo, hi = integer.tonumber(row[2]), integer.tonumber(row[3])
			check(
				"'now' is the server's clock",
				lo == hi and lo >= t0 and lo <= t1,
				lo .. " " .. t0
			)
			check(
				"CURRENT_TIMESTAMP, CURRENT_DATE, and CURRENT_TIME are 'now'",
				row[4] == integer.create(1)
					and row[5] == integer.create(1)
					and row[6] == integer.create(1),
				""
			)
			check("unixepoch('subsec') is a REAL", row[7] == "real", tostring(row[7]))
			check("julianday() is 'now'", row[8] == integer.create(1), "")
		end
		local f = rows(
			db,
			"SELECT datetime('now') GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9] "
				.. "[0-9][0-9]:[0-9][0-9]:[0-9][0-9]'"
		)
		check("datetime('now') is YYYY-MM-DD HH:MM:SS", f and f[1][1] == integer.create(1), "")

		-- a subquery that reads the clock in FROM runs again each time, and gives 'now' too
		local sub = rows(db, "SELECT x = datetime('now') FROM (SELECT datetime('now') AS x)")
		check("'now' in a subquery in FROM", sub and sub[1][1] == integer.create(1), "")

		assert(
			db:try(
				"CREATE TABLE log (id INTEGER PRIMARY KEY, at TEXT DEFAULT CURRENT_TIMESTAMP, "
					.. "d TEXT DEFAULT (date('now', 'start of month')), msg TEXT) STRICT"
			)
		)
		local t2 = os.time()
		assert(db:try("INSERT INTO log (msg) VALUES ('a'), ('b')"))
		local l = rows(
			db,
			"SELECT count(DISTINCT at), min(unixepoch(at)), "
				.. "min(d = date('now', 'start of month')) FROM log"
		)
		check(
			"DEFAULT CURRENT_TIMESTAMP is the inserting statement's time",
			l
				and l[1][1] == integer.create(1)
				and integer.tonumber(l[1][2]) >= t2
				and integer.tonumber(l[1][2]) <= os.time()
				and l[1][3] == integer.create(1),
			l and tostring(l[1][2])
		)

		-- the zone of localtime and utc
		local plus2 = Database.memory({ timeZone = "+02:00" })
		local z = rows(
			plus2,
			"SELECT datetime('2024-01-01 00:00', 'localtime'), datetime('2024-01-01 02:00', 'utc')"
		)
		check(
			"timeZone sets localtime's zone",
			z and z[1][1] == "2024-01-01 02:00:00" and z[1][2] == "2024-01-01 00:00:00",
			z and (tostring(z[1][1]) .. " " .. tostring(z[1][2]))
		)
		local ny = Database.memory({ timeZone = "America/New_York" })
		local zy = rows(
			ny,
			"SELECT datetime('2024-07-01 12:00', 'localtime'), "
				.. "datetime('2024-01-01 12:00', 'localtime')"
		)
		check(
			"a named zone follows its daylight saving time",
			zy and zy[1][1] == "2024-07-01 08:00:00" and zy[1][2] == "2024-01-01 07:00:00",
			zy and (tostring(zy[1][1]) .. " " .. tostring(zy[1][2]))
		)
		local utc = rows(Database.memory(), "SELECT datetime('2024-07-01 12:00', 'localtime')")
		check("localtime is UTC by default", utc and utc[1][1] == "2024-07-01 12:00:00", "")
		local badZone = errorOf(
			Database.memory({ timeZone = "Nowhere/Atlantis" }),
			"SELECT datetime(0, 'localtime')"
		)
		check("an unknown zone fails", badZone ~= "", badZone)
		local nan = "2024-01-01 12:00:00." .. string.rep("9", 400)
		for _, m in { "localtime", "utc" } do
			local e = errorOf(ny, "SELECT datetime('" .. nan .. "', '" .. m .. "')")
			check(
				"seconds that aren't a number fail " .. m .. " as in SQLite",
				string.find(e, "local time unavailable", 1, true) ~= nil,
				e
			)
		end

		-- ADD COLUMN on an empty table takes a default that changes, worked out for each row
		assert(db:try("CREATE TABLE late (id INTEGER PRIMARY KEY)"))
		assert(db:try("ALTER TABLE late ADD COLUMN at TEXT DEFAULT CURRENT_TIMESTAMP"))
		assert(db:try("INSERT INTO late (id) VALUES (1)"))
		local late = rows(db, "SELECT at = datetime('now') FROM late")
		check(
			"ADD COLUMN on an empty table takes CURRENT_TIMESTAMP",
			late and late[1][1] == integer.create(1),
			""
		)
		local refused = errorOf(db, "ALTER TABLE late ADD COLUMN d TEXT DEFAULT (date('now'))")
		check(
			"ADD COLUMN on a table with rows refuses a default that changes",
			string.find(refused, "non-constant default", 1, true) ~= nil,
			refused
		)
	end

	-- JSON nesting ----------------------------------------------------------------------------
	if Json then
		local db = Database.memory()
		local TOO_DEEP = "JSON is nested more than 512 levels deep"
		local function nest(n: number): string
			return string.rep("[", n) .. string.rep("]", n)
		end
		local d511, d512 = nest(511), nest(512)
		local function value(sql: string, params: any?)
			local r, e = rows(db, sql, params)
			return if r then r[1][1] else nil, e
		end
		check(
			"512 levels are valid JSON",
			value("SELECT json_valid(?1)", { d512 }) == integer.create(1),
			""
		)
		check(
			"513 levels aren't",
			value("SELECT json_valid(?1)", { "[" .. d512 .. "]" }) == integer.create(0),
			""
		)
		local keys512 = "$" .. string.rep(".a", 512)
		local keys513 = keys512 .. ".a"
		local fits = {
			{
				"json_set making 512 levels",
				"SELECT json_valid(json_set('{}', ?1, 1))",
				{ keys512 },
			},
			{
				"json_insert making 512 levels",
				"SELECT json_valid(json_insert('{}', ?1, 1))",
				{ keys512 },
			},
			{
				"json_set of 511 levels in an array",
				"SELECT json_valid(json_set('[0]', '$[0]', json(?1)))",
				{ d511 },
			},
			{ "json_array around 511 levels", "SELECT json_valid(json_array(json(?1)))", { d511 } },
			{
				"json_extract of two paths of 511 levels",
				"SELECT json_valid(json_extract(?1, '$', '$'))",
				{ d511 },
			},
			{
				"json_group_array around 511 levels",
				"SELECT json_valid(json_group_array(json(?1)))",
				{ d511 },
			},
			{
				"json_patch of 512 levels",
				"SELECT json_valid(json_patch(?1, ?1))",
				{ '{"a":' .. d511 .. "}" },
			},
			{
				"brackets in a string",
				"SELECT json_valid(json_array(json(?1)))",
				{ '["' .. string.rep("[", 2000) .. '"]' },
			},
			{
				"json_array around a JSON aggregate of 511 levels",
				"SELECT json_valid(json_array(json_group_array(json(?1))))",
				{ string.rep("[", 510) .. string.rep("]", 510) },
			},
		}
		for _, c in fits do
			local v, e = value(c[2], c[3])
			check(c[1] .. " works", v == integer.create(1), e or tostring(v))
		end
		local deep = {
			{ "json_set making 513 levels", "SELECT json_set('{}', ?1, 1)", { keys513 } },
			{ "json_insert making 513 levels", "SELECT json_insert('{}', ?1, 1)", { keys513 } },
			{
				"json_replace with 512 levels in an array",
				"SELECT json_replace('[0]', '$[0]', json(?1))",
				{ d512 },
			},
			{
				"json_set with 512 levels in an object",
				"SELECT json_set('{}', '$.a', json(?1))",
				{ d512 },
			},
			{ "json_array around 512 levels", "SELECT json_array(json(?1))", { d512 } },
			{ "json_object around 512 levels", "SELECT json_object('a', json(?1))", { d512 } },
			{ "json_array around json_array", "SELECT json_array(json_array(json(?1)))", { d511 } },
			{
				"json_extract of two paths of 512 levels",
				"SELECT json_extract(?1, '$', '$')",
				{ d512 },
			},
			{ "json_group_array around 512 levels", "SELECT json_group_array(json(?1))", { d512 } },
			{
				"json_group_object around 512 levels",
				"SELECT json_group_object('k', ?1 -> '$')",
				{ d512 },
			},
			{
				"json_array around a JSON aggregate of 512 levels",
				"SELECT json_array(json_group_array(json(?1)))",
				{ d511 },
			},
			{
				"json_object around a JSON aggregate with brackets in strings",
				"SELECT json_object('a', json_group_object('k', json(?1)))",
				{ string.rep("[", 511) .. '"]]"' .. string.rep("]", 511) },
			},
		}
		for _, c in deep do
			local ok, r = db:try(c[2], c[3])
			local e = if ok then "" else tostring(r)
			check(c[1] .. " fails", string.find(e, TOO_DEEP, 1, true) ~= nil, e)
		end
		-- a path that can't be made changes nothing, however long
		local same = value("SELECT json_set('{}', ?1, 1)", { keys513 .. "[3]" })
		check("a long path that can't be made changes nothing", same == "{}", tostring(same))
	end

	-- a date function reads long text in time linear in its length -----------------------------
	if DT then
		local dates = Database.memory()
		local function first(sql: string, params: any?)
			local r = rows(dates, sql, params)
			return if r then r[1][1] else nil
		end
		local long = string.rep("1", 32000) .. "x"
		for _, sql in
			{
				"SELECT date(?)",
				"SELECT date('2024-01-01', 'weekday ' || ?)",
				"SELECT date('2024-01-01', '+' || ? || ' days')",
			}
		do
			local t0 = os.clock()
			local got = first(sql, { long })
			local ms = (os.clock() - t0) * 1000
			check(sql .. " is fast on long digits", got == NULL and ms < 40, `{ms} ms`)
		end
		check("a number of days is a date", first("SELECT date(' 2460311.5 ')") == "2024-01-02")
	end

	-- without the optional mods -------------------------------------------------------------
	local db = Database.memory()
	local okRun, eRun = pcall(function()
		Database.setDatetime(nil)
		Database.setId(nil)
		Database.setPack(nil)
		Database.setJson(nil)
		local cases = {
			{ "SELECT date('2024-01-01')", "date needs the lib_datetime mod" },
			{ "SELECT CURRENT_TIMESTAMP", "current_timestamp needs the lib_datetime mod" },
			{ "SELECT strftime('%Y', 0)", "strftime needs the lib_datetime mod" },
			{ "SELECT uuid7()", "uuid7 needs the lib_id mod" },
			{ "SELECT ulid()", "ulid needs the lib_id mod" },
			{ "SELECT compress('x')", "compress needs the lib_pack mod" },
			{ "SELECT json_set('{}', '$.a', 1)", "json_set needs the json mod" },
			{ "SELECT json_group_array(1)", "json_group_array needs the json mod" },
			{
				"CREATE TABLE nd (id INTEGER PRIMARY KEY, at TEXT DEFAULT CURRENT_TIMESTAMP)",
				"current_timestamp needs the lib_datetime mod",
			},
		}
		for _, c in cases do
			local e = errorOf(db, c[1])
			check("without the mod: " .. c[1], string.find(e, c[2], 1, true) ~= nil, e)
		end
	end)
	Database.setDatetime(DT)
	Database.setId(Id)
	Database.setPack(Pack)
	Database.setJson(Json)
	check("the checks without the optional mods ran", okRun, tostring(eRun))
	if DT then
		local back = rows(db, "SELECT date('2024-01-01')")
		check("the date functions work again", back and back[1][1] == "2024-01-01", "")
	end
end
