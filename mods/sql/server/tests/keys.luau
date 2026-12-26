--!nonstrict
-- Checks of foreign keys where SQLite can't answer: what a table's header says of them on every
-- kind of storage, headers from newer engines and from before primary keys were kept, tables
-- that are missing, not wired, locked, half read, or unreadable, two tables of one name, a
-- table alone and in two databases, writes to several tables that a storage refuses, which
-- tables a statement reads, the limits, what the actions (CASCADE, SET NULL, and SET DEFAULT)
-- do in each of those cases, and what differs from SQLite on purpose. check(name, ok, detail)
-- counts each check.

local Database = require("../api")

return function(check: (string, any, any?) -> any)
	local FAILED = "FOREIGN KEY constraint failed"

	-- A storage in memory that counts its reads ("all", and "header" for those of the header
	-- alone) and refuses a write while broken is set, or the write after the next broken ones.
	local function storage(over: any?)
		local real = over or Database.memoryStorage()
		local s = { key = {}, reads = { all = 0, header = 0 }, broken = nil, writes = 0 }
		function s:readAll()
			s.reads.all += 1
			return real:readAll()
		end
		function s:header(): string?
			s.reads.header += 1
			return real:get(0)
		end
		function s:writeAll(entries)
			s.writes += 1
			if s.broken and s.writes > s.broken then
				error("the storage refused the write", 0)
			end
			real:writeAll(entries)
		end
		-- a write from outside
		function s:put(k: number, v: string?)
			real:set(k, v)
		end
		function s:text(): string
			return tostring(real:get(0))
		end
		function s:refuse(after: number?)
			s.writes, s.broken = 0, after
		end
		return s
	end
	-- A database over storages, whose list can change.
	local function over(list, options: any?)
		return Database.new({
			slots = function()
				local slots = {}
				for i, s in list do
					slots[i] = { storage = s, any = true }
				end
				return slots
			end,
			create = function()
				local s = storage()
				table.insert(list, s)
				return { storage = s, any = true }
			end,
		}, options)
	end
	-- A database of the table in storage s alone, whose storage is part of databases over the
	-- lists after it.
	local function alone(s, ...)
		local lists = { ... }
		return Database.open({
			storage = s,
			around = function()
				local out = {}
				for i, list in lists do
					out[i] = table.clone(list)
				end
				return out
			end,
		})
	end
	local function errorOf(db, sql: string, options: any?): string
		local ok, r = db:try(sql, nil, options)
		return if ok then "no error" else tostring(r)
	end
	local function run(db, ...: string)
		for _, sql in { ... } do
			local ok, r = db:try(sql)
			check("runs: " .. sql, ok, tostring(r))
		end
	end
	local function fails(name: string, db, sql: string, want: string)
		local e = errorOf(db, sql)
		check(name, e == want, e)
	end
	local function has(name: string, db, sql: string, want: string)
		local e = errorOf(db, sql)
		check(name, string.find(e, want, 1, true) ~= nil, e)
	end
	local function rows(db, sql: string): string
		local ok, r = db:try(sql)
		if not ok then
			return "error: " .. tostring(r)
		end
		local out = {}
		for _, row in r.data do
			local vs = {}
			for i = 1, #r.columns do
				vs[i] = if row[i] == Database.NULL then "NULL" else tostring(row[i])
			end
			table.insert(out, table.concat(vs, ","))
		end
		return table.concat(out, ";")
	end
	local function same(name: string, got, want)
		check(name, got == want, `{got}`)
	end

	local TEAMS = "CREATE TABLE teams (id INTEGER PRIMARY KEY, name TEXT UNIQUE)"
	local MEMBERS = "CREATE TABLE members (id INTEGER PRIMARY KEY, "
		.. "team INTEGER REFERENCES teams ON DELETE RESTRICT)"

	-- headers ------------------------------------------------------------------------------
	for _, kind in { "memory", "Map Var", "storage brick" } do
		for _, compress in { false, true } do
			if compress and not Database.hasPack() then
				continue
			end
			local label = kind .. (if compress then " compressed" else "")
			local parts = {}
			for i = 1, 2 do
				if kind == "memory" then
					parts[i] = Database.memoryStorage()
				elseif kind == "Map Var" then
					parts[i] = Database.mapStorage({ value = {} })
				else
					local data = { Header = "" }
					for p = 1, 8 do
						data["Page" .. p] = ""
					end
					parts[i] = Database.pageStorage(data, 8)
				end
			end
			local function open()
				return Database.new({
					slots = function()
						return {
							{ storage = parts[1], compress = compress, any = true },
							{ storage = parts[2], compress = compress, any = true },
						}
					end,
				})
			end
			local db = open()
			run(
				db,
				[[CREATE TABLE teams (code TEXT, day INTEGER, n INTEGER UNIQUE,
					PRIMARY KEY (day, code))]],
				[[CREATE TABLE [team, members] (
					id INTEGER PRIMARY KEY, [the day] INTEGER, code TEXT,
					n INTEGER REFERENCES teams (n) ON DELETE RESTRICT ON UPDATE RESTRICT,
					up INTEGER REFERENCES [team, members] CHECK (up <> 9),
					FOREIGN KEY ([the day], code) REFERENCES teams)]],
				"INSERT INTO teams VALUES ('a', 1, 5)",
				"INSERT INTO [team, members] VALUES (1, 1, 'a', 5, 1)"
			)
			local want = "db5 team%2C%20members 2\nneeds "
				.. (if compress then "packed " else "")
				.. "check fkey\ncol id INTEGER pk\ncol the%20day INTEGER\ncol code TEXT\n"
				.. "col n INTEGER\ncol up INTEGER\ncheck 5 up%20<>%209\n"
				.. "fkey teams n to n delete restrict update restrict\n"
				.. "fkey team%2C%20members up to id pk\n"
				.. "fkey teams the%20day,code to day,code pk table"
			same(`{label}: the header`, tostring(parts[2]:get(0)), want)
			-- a new state, read from the storages
			for _, s in parts do
				Database.forget(s.key or s)
			end
			db = open()
			fails(
				`{label}: a key read back`,
				db,
				"INSERT INTO [team, members] VALUES (2, 2, 'a', 5, 1)",
				FAILED
					.. "\nteam, members (the day, code) points at a row that isn't in "
					.. "teams (day, code)"
			)
			fails(
				`{label}: a RESTRICT key read back`,
				db,
				"DELETE FROM teams",
				FAILED .. "\nteam, members (n) still points at teams (n)"
			)
			run(db, "INSERT INTO [team, members] VALUES (2, NULL, 'a', 5, 1)")
			same(
				`{label}: the header after a read`,
				string.gsub(tostring(parts[2]:get(0)), "^db5 %S+ %d+", ""),
				string.gsub(want, "^db5 %S+ %d+", "")
			)
			same(
				`{label}: references`,
				table.concat(Database.inspect(parts[2]).references or {}, " "),
				"teams"
			)
			check(`{label}: no references`, Database.inspect(parts[1]).references == nil)
		end
	end

	-- headers from newer engines, and other tables that can't be read ----------------------
	do
		local s1, s2, s3 = storage(), storage(), storage()
		local db = over({ s1, s2, s3 })
		run(
			db,
			TEAMS,
			MEMBERS,
			"CREATE TABLE plain (id INTEGER PRIMARY KEY)",
			"INSERT INTO teams VALUES (1, 'a'), (2, 'b')",
			"INSERT INTO members VALUES (1, 1)",
			"INSERT INTO plain VALUES (1)"
		)
		local good = s2:text()
		local free = "DELETE FROM teams WHERE id = 2"
		for _, c in
			{
				{
					"a word needs doesn't know",
					string.gsub(good, "needs fkey", "needs fkey later"),
				},
				{ "an unknown action", string.gsub(good, "delete restrict", "delete cascade2") },
				{ "an unknown word of a key", string.gsub(good, "delete restrict", "later") },
				{ "a bad key", string.gsub(good, "fkey teams team to id", "fkey teams zz to id") },
				{ "an unknown line", good .. "\nlater 5" },
			}
		do
			for _, fresh in { false, true } do
				local label = c[1] .. (if fresh then ", never read" else "")
				s2:put(0, c[2])
				if fresh then
					Database.forget(s2.key)
				else
					Database.inspect(s2)
				end
				has(label .. ": a delete", db, free, "can't read table members")
				has(label .. ": its message", db, free, "which points at table teams")
				has(
					label .. ": a key change",
					db,
					"UPDATE teams SET id = 5 WHERE id = 2",
					"can't read table members"
				)
				has(label .. ": a drop", db, "DROP TABLE teams", "can't read table members")
				has(
					label .. ": a rename",
					db,
					"ALTER TABLE teams RENAME TO clubs",
					"can't read table members"
				)
				has(
					label .. ": a column's rename",
					db,
					"ALTER TABLE teams RENAME COLUMN id TO nr",
					"can't read table members"
				)
				run(
					db,
					"UPDATE teams SET name = 'x' WHERE id = 7",
					"INSERT OR IGNORE INTO teams VALUES (1, 'a')",
					"UPDATE plain SET id = 2",
					"DELETE FROM plain WHERE id = 9"
				)
			end
		end
		-- one that isn't a header at all says nothing of its keys
		s2:put(0, "db9 what")
		run(db, "DELETE FROM teams WHERE id = 9")
		s2:put(0, good)
		-- pages past the limits, and a storage that stops reading
		local most = Database.tableLimits.pages
		for i = 2, most + 1 do
			s2:put(i, `{i},n`)
		end
		for _, fresh in { false, true } do
			if fresh then
				Database.forget(s2.key)
			end
			has("a table too large: a delete", db, free, "can't read table members")
		end
		for i = 2, most + 1 do
			s2:put(i, nil)
		end
		run(db, "DELETE FROM teams WHERE id = 9")
		has("and read again", db, "DELETE FROM teams", "members (team) still points at teams (id)")
		-- the parent
		local teams = s1:text()
		s1:put(0, (string.gsub(teams, "^db%d", "db9")))
		run(db, "INSERT INTO members VALUES (2, NULL)", "DELETE FROM members WHERE id = 2")
		check(
			"a parent that can't be read",
			errorOf(db, "INSERT INTO members VALUES (2, 1)") ~= "no error"
		)
		s1:put(0, teams)
	end
	do
		-- a Map Var over the size limit
		local map = { value = {} }
		local s1, s2 = storage(), Database.mapStorage(map)
		local db = over({ s1, s2 })
		run(
			db,
			TEAMS,
			MEMBERS,
			"INSERT INTO teams VALUES (1, 'a')",
			"INSERT INTO members VALUES (1, 1)"
		)
		local entries = table.clone(map.value)
		local long = string.rep("x", 60000)
		for i = 2, 3000 do
			entries[i] = long
		end
		map.value = entries
		for _, fresh in { false, true } do
			if fresh then
				Database.forget(s2.key or map)
			end
			has(
				"a Map Var too large: a delete",
				db,
				"DELETE FROM teams",
				"can't read table members"
			)
		end
	end

	-- a parent that is missing or has no such key -------------------------------------------
	do
		local db = Database.memory()
		run(db, MEMBERS, "INSERT INTO members VALUES (1, NULL)", "DELETE FROM members")
		local wire = "no such table: teams\nmembers (team) points at it: wire its SQL Table gate "
			.. "to the same SQL Database gate"
		fails("a missing parent", db, "INSERT INTO members VALUES (1, 1)", wire)
		run(db, "INSERT INTO members VALUES (1, NULL)")
		fails("a missing parent: UPDATE", db, "UPDATE members SET team = 1", wire)
		run(db, "UPDATE members SET id = 2", "CREATE TABLE teams (name TEXT)")
		has(
			"a parent made later without the key",
			db,
			"INSERT INTO members VALUES (1, 1)",
			'foreign key mismatch - "members" referencing "teams"\n'
		)
		run(db, "INSERT INTO members VALUES (3, NULL)", "DELETE FROM members WHERE id = 3")
		run(db, "DROP TABLE teams", TEAMS, "INSERT INTO teams VALUES (1, 'a')")
		run(
			db,
			"INSERT INTO members VALUES (1, 1)",
			"CREATE TABLE b (t TEXT, n INTEGER, u INTEGER)"
		)
		run(db, "CREATE UNIQUE INDEX b_t ON b (t)")
		for _, c in
			{
				{ "a INTEGER REFERENCES b (u)", "b (u) is not a PRIMARY KEY or UNIQUE" },
				{ "a INTEGER REFERENCES b (zz)", "table b has no column zz" },
				{ "a INTEGER REFERENCES b (t)", "c.a is INTEGER and b.t is TEXT" },
				{ "a REAL REFERENCES teams", "c.a is REAL and teams.id is INTEGER" },
				{ "a TEXT REFERENCES teams (name), b INTEGER REFERENCES b", "name the column" },
				{
					"a INTEGER, b INTEGER, FOREIGN KEY (a, b) REFERENCES teams",
					"c (a, b) has 2 columns, and the primary key of teams has 1",
				},
			}
		do
			has("CREATE TABLE: " .. c[1], db, `CREATE TABLE c ({c[1]})`, "foreign key mismatch")
			has("and why: " .. c[1], db, `CREATE TABLE c ({c[1]})`, c[2])
		end
		run(db, "CREATE TABLE c (a TEXT REFERENCES b (t))", "INSERT INTO b VALUES ('x', 1, 1)")
		has(
			"ADD COLUMN without the key",
			db,
			"ALTER TABLE c ADD COLUMN n INTEGER REFERENCES b (u)",
			"b (u) is not a PRIMARY KEY or UNIQUE"
		)
		run(db, "INSERT INTO c VALUES ('x')", "DROP INDEX b_t")
		has("a dropped UNIQUE index: insert", db, "INSERT INTO c VALUES ('x')", "is not a PRIMARY")
		has("a dropped UNIQUE index: delete", db, "DELETE FROM b", "is not a PRIMARY")
		run(
			db,
			"INSERT INTO c VALUES (NULL)",
			"UPDATE b SET n = 5",
			"CREATE UNIQUE INDEX q ON b (t)"
		)
		fails("and back", db, "DELETE FROM b", FAILED .. "\nc (a) still points at b (t)")
	end
	do
		-- a table from before primary keys that aren't the row id were kept
		local s1, s2 = storage(), storage()
		s1:put(0, "db1 players 1\ncol player TEXT notnull unique\ncol n INTEGER\nunique player")
		s1:put(1, "1,sa,i1")
		local db = over({ s1, s2 })
		fails(
			"an old parent's primary key",
			db,
			"CREATE TABLE c (p TEXT REFERENCES players)",
			'foreign key mismatch - "c" referencing "players"\nthe primary key of players isn\'t '
				.. "known: name the column, as in REFERENCES players(player)"
		)
		run(db, "CREATE TABLE c (p TEXT REFERENCES players(player))", "INSERT INTO c VALUES ('a')")
		has("an old parent, named", db, "INSERT INTO c VALUES ('b')", FAILED)
		-- a child keeps the columns it found, for a parent whose header doesn't say
		run(db, "DROP TABLE c", "DROP TABLE players")
		run(
			db,
			"CREATE TABLE players (player TEXT PRIMARY KEY, n INTEGER)",
			"CREATE TABLE c (p TEXT REFERENCES players)",
			"INSERT INTO players VALUES ('a', 1)"
		)
		s1:put(0, (string.gsub(s1:text(), "\npk [^\n]+", "")))
		run(db, "INSERT INTO c VALUES ('a')")
		has("a child's own note of the key", db, "INSERT INTO c VALUES ('b')", FAILED)
		run(db, "ALTER TABLE players RENAME COLUMN player TO who", "INSERT INTO c VALUES ('a')")
		has("which a rename changes", db, "INSERT INTO c VALUES ('b')", "players (who)")
	end

	-- locked and half read tables --------------------------------------------------------------
	do
		local list = { storage(), storage() }
		local db, other = over(list), over(list)
		run(db, TEAMS, MEMBERS, "INSERT INTO teams VALUES (1, 'a'), (2, 'b')")
		run(other, "BEGIN", "INSERT INTO members VALUES (1, 1)")
		has("a locked child", db, "DELETE FROM teams WHERE id = 2", "changed table members")
		run(db, "UPDATE teams SET name = 'c' WHERE id = 1")
		run(other, "ROLLBACK", "BEGIN", "UPDATE teams SET name = 'd' WHERE id = 1")
		has("a locked parent", db, "INSERT INTO members VALUES (1, 1)", "changed table teams")
		run(db, "INSERT INTO members VALUES (1, NULL)")
		run(other, "COMMIT")
		run(db, "UPDATE members SET team = 1", "DELETE FROM teams WHERE id = 2")
		-- a transaction that breaks a key and mends it: each statement is checked by itself
		run(db, "BEGIN")
		has("a key broken in a transaction", db, "DELETE FROM teams", FAILED)
		run(db, "DELETE FROM members", "DELETE FROM teams", "COMMIT")
		same("and committed", rows(db, "SELECT count(*) FROM teams"), "0")
	end
	do
		local list = { storage(), storage() }
		local db = over(list)
		run(db, TEAMS, MEMBERS, "INSERT INTO teams VALUES (1, 'a'), (2, 'b')")
		run(
			db,
			"WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 9000) "
				.. "INSERT INTO members SELECT i, 1 FROM n",
			"INSERT INTO members (team) SELECT team FROM members"
		)
		Database.forget(list[2].key)
		local e = errorOf(db, "DELETE FROM teams WHERE id = 2", { maxTime = 1 })
		check(
			"a child half read",
			string.find(e, "^query too large: it ran longer than 1 ms,\n") ~= nil
				and string.find(
						e,
						"reading table members, which points at table teams",
						1,
						true
					)
					~= nil,
			e
		)
		local tries = 1
		while e ~= "no error" and tries < 500 do
			e = errorOf(db, "DELETE FROM teams WHERE id = 2", { maxTime = 1 })
			tries += 1
		end
		check("goes on with it", e == "no error" and tries > 1, `{tries} tries: {e}`)
		has("and reads it whole", db, "DELETE FROM teams", FAILED)
	end

	-- which tables a statement reads -----------------------------------------------------------
	do
		-- the big one is in a Map Var
		local map = { value = {} }
		local list = { storage(), storage(Database.mapStorage(map)), storage(), storage() }
		local db = over(list)
		run(
			db,
			"CREATE TABLE plain (id INTEGER PRIMARY KEY)",
			"CREATE TABLE big (id INTEGER PRIMARY KEY, v TEXT)",
			TEAMS,
			MEMBERS,
			"INSERT INTO plain VALUES (1), (2), (3), (4)",
			"INSERT INTO big VALUES (1, 'a')",
			"INSERT INTO teams VALUES (1, 'a'), (2, 'b')",
			"INSERT INTO members VALUES (1, 1)",
			"SELECT * FROM big"
		)
		local function counts(f): string
			local before = {}
			for i, s in list do
				before[i] = table.clone(s.reads)
			end
			f()
			local out = {}
			for i, s in list do
				out[i] = `{s.reads.all - before[i].all}+{s.reads.header - before[i].header}`
			end
			return table.concat(out, " ")
		end
		local big = list[2]
		local entries = table.clone(map.value)
		for i = 2, 400 do
			entries[i] = `{i},s{string.rep("x", 1000)}`
		end
		map.value = entries
		same(
			"a delete from a plain table reads no other, one changed from outside too",
			string.sub(
				counts(function()
					run(db, "DELETE FROM plain WHERE id = 1")
				end),
				-11
			),
			"0+0 0+0 0+0"
		)
		same(
			"a delete from a parent reads its children",
			string.gsub(
				counts(function()
					run(db, "DELETE FROM teams WHERE id = 2")
				end),
				"%d+%+0 (%S+) %d+%+0 (%d)%+0",
				"%1 %2"
			),
			"0+0 1"
		)
		same(
			"an insert into a child doesn't read the others",
			string.sub(
				counts(function()
					run(db, "INSERT INTO members VALUES (2, 1)")
				end),
				1,
				7
			),
			"0+0 0+0"
		)
		Database.forget(big.key)
		same(
			"one never read gives its header alone, once",
			string.sub(
				counts(function()
					local plain = alone(list[1], list)
					run(plain, "DELETE FROM plain WHERE id = 2", "DELETE FROM plain WHERE id = 3")
				end),
				5
			),
			"0+1 0+0 0+0"
		)
	end

	-- names: two tables of one, and a table alone ---------------------------------------------
	do
		local t1, t2, m1, m2 = storage(), storage(), storage(), storage()
		run(over({ t1 }), TEAMS, "INSERT INTO teams VALUES (1, 'a')")
		run(over({ t2 }), TEAMS, "INSERT INTO teams VALUES (2, 'b')")
		run(over({ t1, m1 }), MEMBERS, "INSERT INTO members VALUES (1, 1)")
		run(over({ m2 }), MEMBERS)
		local db = over({ t1, t2, m1, m2 })
		run(db, "UPDATE teams SET name = 'c'")
		has("the first table of a name counts", db, "DELETE FROM teams", "still points at teams")
		has("for its children too", db, "INSERT INTO members VALUES (2, 2)", FAILED)
		has("alone, a parent", alone(t1, { t1, m1 }), "DELETE FROM teams", "still points at teams")
		has("alone, a child", alone(m1, { m1, t1 }), "UPDATE members SET team = 2", FAILED)
		run(alone(m1, { m1, t1 }), "UPDATE members SET team = 1")
		run(alone(m1, { m1, t2 }), "UPDATE members SET team = 2")
		run(alone(m1, { m1, t1 }), "UPDATE members SET team = 1")
		has(
			"alone, wired to none",
			alone(m1),
			"UPDATE members SET team = 2",
			"no such table: teams\nmembers (team) points at it: wire"
		)
		local both = alone(m1, { m1, t1 }, { m1, t2 })
		fails(
			"in two databases with different parents",
			both,
			"UPDATE members SET team = 1",
			"no error"
		)
		fails(
			"a new key there",
			both,
			"INSERT INTO members VALUES (9, 1)",
			"can't tell which table members (team) points at:\ntable members is wired to SQL "
				.. "Database gates that have different tables named teams"
		)
		run(both, "INSERT INTO members VALUES (9, NULL)", "DELETE FROM members WHERE id = 9")
		run(alone(m1, { m1, t1 }, { m1 }, { t1, m1 }), "INSERT INTO members VALUES (9, 1)")
		run(alone(m1, { m1, t1 }), "DELETE FROM members WHERE id = 9")
		-- children in any of the databases count
		has(
			"a child in the second database",
			alone(t1, { t1 }, { t1, m1 }),
			"DELETE FROM teams",
			"still points at teams"
		)
		-- the second table of its name touches no other, and its keys aren't checked
		run(alone(t2, { t1, t2, m1 }), "DELETE FROM teams", "INSERT INTO teams VALUES (2, 'b')")
		run(alone(m2, { t1, m1, m2 }), "INSERT INTO members VALUES (1, 77)", "DELETE FROM members")
		-- but a key to its own table is
		local s1, s2 = storage(), storage()
		local TREE = "CREATE TABLE tree (id INTEGER PRIMARY KEY, up INTEGER REFERENCES tree)"
		run(over({ s1 }), TREE)
		run(over({ s2 }), TREE, "INSERT INTO tree VALUES (1, 1), (2, 1)")
		has("a copy's own rows", alone(s2, { s1, s2 }), "INSERT INTO tree VALUES (3, 9)", FAILED)
		has("a copy's deletes", alone(s2, { s1, s2 }), "DELETE FROM tree WHERE id = 1", FAILED)
		run(alone(s2), "INSERT INTO tree VALUES (3, 3)", "DELETE FROM tree")
	end

	-- writes to several tables, all or none ----------------------------------------------------
	do
		local s1, s2, s3 = storage(), storage(), storage()
		local list = { s1, s2, s3 }
		local db = over(list)
		run(
			db,
			TEAMS,
			MEMBERS,
			"CREATE TABLE fans (id INTEGER PRIMARY KEY, team TEXT REFERENCES teams (name))",
			"INSERT INTO teams VALUES (1, 'a')",
			"INSERT INTO members VALUES (1, 1)",
			"INSERT INTO fans VALUES (1, 'a')"
		)
		local function texts(): string
			local out = {}
			for i, s in list do
				local all = {}
				for k, v in s:readAll() do
					table.insert(all, `{k}={v}`)
				end
				table.sort(all)
				out[i] = table.concat(all, "|")
			end
			return table.concat(out, "\n--\n")
		end
		local before = texts()
		for i, s in list do
			for _, sql in
				{
					"ALTER TABLE teams RENAME TO clubs",
					"ALTER TABLE teams RENAME COLUMN name TO title",
				}
			do
				if i == 2 and string.find(sql, "COLUMN") then
					-- members doesn't point at that column
					continue
				end
				-- a storage that takes no write but the one that puts it back
				local real = s.writeAll
				s.writeAll = function(self, entries)
					s.writeAll = real
					error("the storage refused the write", 0)
				end
				fails(`table {i} refuses: {sql}`, db, sql, "the storage refused the write")
				s.writeAll = real
				same(`table {i} refuses: all as before`, texts(), before)
				run(db, "INSERT INTO members VALUES (5, 1)", "DELETE FROM members WHERE id = 5")
				run(db, "INSERT INTO fans VALUES (5, 'a')", "DELETE FROM fans WHERE id = 5")
				before = texts()
			end
			-- a commit
			run(
				db,
				"BEGIN",
				"UPDATE teams SET name = 'b' WHERE id = 7",
				"INSERT INTO teams VALUES (2, 'q')",
				"INSERT INTO members VALUES (2, 2)",
				"INSERT INTO fans VALUES (2, 'q')"
			)
			local real = s.writeAll
			s.writeAll = function(self, entries)
				s.writeAll = real
				error("the storage refused the write", 0)
			end
			fails(`table {i} refuses a commit`, db, "COMMIT", "the storage refused the write")
			s.writeAll = real
			same(`table {i} refuses a commit: all as before`, texts(), before)
			same(`table {i}: read again`, rows(db, "SELECT count(*) FROM teams"), "1")
		end
		-- the storage that refuses goes on refusing: the others are put back, and it is named
		s3:refuse(0)
		has(
			"a table that can't be put back",
			db,
			"ALTER TABLE teams RENAME TO clubs",
			"the storage refused the write\nand table fans couldn't be put back as it was"
		)
		s3:refuse(nil)
		same("the others are", texts(), before)
		-- a drop
		run(db, "DELETE FROM members", "DELETE FROM fans")
		before = texts()
		local real = s1.writeAll
		s1.writeAll = function(self, entries)
			s1.writeAll = real
			error("the storage refused the write", 0)
		end
		fails("a refused drop", db, "DROP TABLE teams", "the storage refused the write")
		same("a refused drop: as before", texts(), before)
		run(db, "SELECT * FROM teams", "DROP TABLE teams")
		run(db, TEAMS, "INSERT INTO teams VALUES (1, 'a')", "INSERT INTO members VALUES (1, 1)")
		-- a child that isn't wired keeps the old name
		local without = over({ s1, s3 })
		run(without, "ALTER TABLE teams RENAME TO clubs")
		has(
			"a child that wasn't wired",
			db,
			"INSERT INTO members VALUES (2, 1)",
			"no such table: teams"
		)
		run(db, "INSERT INTO fans VALUES (1, 'a')")
		has("one that was", db, "INSERT INTO fans VALUES (2, 'b')", "clubs (name)")
	end

	-- limits, and the indexes of foreign keys --------------------------------------------------
	do
		local db = Database.memory()
		local most, keys = Database.limits.indexes, Database.limits.foreignKeys
		run(db, "CREATE TABLE p (id INTEGER PRIMARY KEY)", "INSERT INTO p VALUES (1), (2)")
		local cols = {}
		for i = 1, keys do
			table.insert(cols, `k{i} INTEGER REFERENCES p`)
		end
		has(
			"too many foreign keys",
			db,
			`CREATE TABLE c ({table.concat(cols, ", ")}, x INTEGER REFERENCES p)`,
			`too many foreign keys on c: the most is {keys}`
		)
		for i = 1, most do
			table.insert(cols, `u{i} INTEGER UNIQUE`)
		end
		run(
			db,
			`CREATE TABLE c ({table.concat(cols, ", ")})`,
			"INSERT INTO c (k1, u1) VALUES (1, 1)"
		)
		has(
			"another by ADD COLUMN",
			db,
			"ALTER TABLE c ADD COLUMN x INTEGER REFERENCES p",
			`too many foreign keys on c: the most is {keys}`
		)
		has("an index too many", db, "CREATE INDEX i ON c (k1)", "too many indexes")
		same("a table at both limits", rows(db, "SELECT u1 FROM c WHERE k1 = 1"), "1")
		has("whose keys work", db, "DELETE FROM p WHERE id = 1", "c (k1) still points at p (id)")

		run(db, "CREATE TABLE d (n INTEGER, k INTEGER REFERENCES p, j INTEGER REFERENCES p)")
		run(db, "INSERT INTO d VALUES (1, 2, NULL), (2, NULL, 2), (3, 2, 2)")
		for _, sql in
			{
				"SELECT 1",
				"CREATE INDEX d_k ON d (k)",
				"CREATE INDEX d_n ON d (n)",
				"DROP INDEX d_k",
				"CREATE UNIQUE INDEX d_kn ON d (k, n)",
				"CREATE INDEX d_j ON d (j)",
				"DROP INDEX d_n",
				"DROP INDEX d_j",
				"DROP INDEX d_kn",
			}
		do
			run(db, sql)
			same("rows by the key after " .. sql, rows(db, "SELECT n FROM d WHERE k = 2"), "1;3")
			same("the other key after " .. sql, rows(db, "SELECT n FROM d WHERE j = 2"), "2;3")
			run(db, "INSERT INTO d VALUES (4, 1, 1)", "DELETE FROM d WHERE k = 1 AND j = 1")
			has(
				"a delete after " .. sql,
				db,
				"DELETE FROM p WHERE id = 2",
				"still points at p (id)"
			)
		end
		has(
			"an index of a key has no name to drop",
			db,
			"DROP INDEX autoindex_fkey_k",
			"no such index"
		)
		has(
			"CREATE TABLE AS keeps no key",
			db,
			"CREATE TABLE e AS SELECT * FROM d WHERE n = 9",
			"no error"
		)
	end

	-- actions ------------------------------------------------------------------------------------

	-- Every entry of these storages, as text.
	local function texts(list): string
		local out = {}
		for i, s in list do
			local all = {}
			for k, v in s:readAll() do
				table.insert(all, `{k}={v}`)
			end
			table.sort(all)
			out[i] = table.concat(all, "|")
		end
		return table.concat(out, "\n--\n")
	end
	local function chain(n: number): string
		return `WITH RECURSIVE k(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM k WHERE i < {n}) `
	end
	-- n members of team 1, with the ids from 1
	local function fillMembers(db, n: number)
		for at = 0, n - 1, 10000 do
			run(
				db,
				chain(math.min(10000, n - at)) .. `INSERT INTO members SELECT {at} + i, 1 FROM k`
			)
		end
	end
	local HAND = "CREATE TABLE members (id INTEGER PRIMARY KEY, team INTEGER REFERENCES teams "
	local CASCADES = "ON DELETE CASCADE ON UPDATE CASCADE)"

	-- kept in the header, on each kind of storage
	for _, kind in { "memory", "Map Var", "storage brick" } do
		for _, c in
			{
				{ "ON DELETE CASCADE", "delete cascade", "1,a;2,b|2,2" },
				{ "ON UPDATE CASCADE", "update cascade", "1,a;3,c;9,b|1,3;2,9" },
				{
					"ON DELETE SET NULL ON UPDATE SET DEFAULT",
					"delete null update default",
					"1,a;9,b|1,NULL;2,1",
				},
				{
					"ON DELETE SET DEFAULT ON UPDATE SET NULL",
					"delete default update null",
					"1,a;9,b|1,1;2,NULL",
				},
				{
					"ON DELETE CASCADE ON UPDATE RESTRICT",
					"delete cascade update restrict",
					"1,a;2,b|2,2",
				},
			}
		do
			local label = `{kind}, {c[1]}`
			local parts = {}
			for i = 1, 2 do
				if kind == "memory" then
					parts[i] = Database.memoryStorage()
				elseif kind == "Map Var" then
					parts[i] = Database.mapStorage({ value = {} })
				else
					local data = { Header = "" }
					for p = 1, 8 do
						data["Page" .. p] = ""
					end
					parts[i] = Database.pageStorage(data, 8)
				end
			end
			local function open()
				for _, s in parts do
					Database.forget(s.key or s)
				end
				return over(parts)
			end
			local db = open()
			run(
				db,
				"CREATE TABLE teams (id INTEGER PRIMARY KEY, name TEXT)",
				"CREATE TABLE members (id INTEGER PRIMARY KEY, "
					.. `team INTEGER DEFAULT 1 REFERENCES teams {c[1]})`,
				"INSERT INTO teams VALUES (1, 'a'), (2, 'b'), (3, 'c')",
				"INSERT INTO members VALUES (1, 3), (2, 2)"
			)
			local want = "needs fkey actions\ncol id INTEGER pk\ncol team INTEGER default i1\n"
				.. `fkey teams team to id pk {c[2]}`
			local got = string.gsub(tostring(parts[2]:get(0)), "^[^\n]+\n", "")
			same(`{label}: the header`, got, want)
			-- a new state, read from the storages
			db = open()
			db:try("DELETE FROM teams WHERE id = 3")
			db:try("UPDATE teams SET id = 9 WHERE id = 2")
			db = open()
			local left = rows(db, "SELECT id, name FROM teams")
				.. "|"
				.. rows(db, "SELECT id, team FROM members")
			same(`{label}: read back, and what it did`, left, c[3])
			got = string.gsub(tostring(parts[2]:get(0)), "^[^\n]+\n", "")
			same(`{label}: the header after it`, got, want)
		end
	end
	do
		-- a table with RESTRICT alone needs no newer engine than before
		local s1, s2 = storage(), storage()
		run(over({ s1, s2 }), TEAMS, MEMBERS)
		check("no word for RESTRICT", string.find(s2:text(), "actions", 1, true) == nil, s2:text())
	end

	-- limits: rows, time, and how deep
	do
		local s1, s2 = storage(), storage()
		local list = { s1, s2 }
		local db = over(list)
		run(
			db,
			"CREATE TABLE teams (id INTEGER PRIMARY KEY)",
			HAND .. CASCADES,
			"INSERT INTO teams VALUES (1), (2)"
		)
		fillMembers(db, 50000)
		run(db, "UPDATE members SET team = 2 WHERE id = 50000")
		local before = texts(list)
		fails(
			"a cascade over the most rows",
			db,
			"DELETE FROM teams",
			"query too large: it changes more than 50000 rows"
		)
		same("changes nothing", texts(list), before)
		same("in memory too", rows(db, "SELECT count(*), min(team) FROM members"), "50000,1")
		local r = db:exec("DELETE FROM teams WHERE id = 1")
		same("the most rows, with the row itself", r.changes, 1)
		same("are gone", rows(db, "SELECT * FROM members"), "50000,2")
		run(db, "DELETE FROM teams", "INSERT INTO teams VALUES (1), (2)")
		fillMembers(db, 30)
		before = texts(list)
		local few = "query too large: it changes more than 30 rows"
		for _, sql in
			{
				"DELETE FROM teams WHERE id = 1",
				"UPDATE teams SET id = 5 WHERE id = 1",
				"INSERT OR REPLACE INTO teams VALUES (1)",
				"UPDATE OR FAIL teams SET id = 5 WHERE id = 1",
				"UPDATE OR REPLACE teams SET id = 1 WHERE id = 2",
			}
		do
			local e = errorOf(db, sql, { maxWrite = 30 })
			check("the row limit: " .. sql, e == few, e)
			same("the row limit, nothing changed: " .. sql, texts(list), before)
		end
		-- the rows of a dropped table don't count, those its actions change do
		same(
			"DROP TABLE over the limit",
			errorOf(db, "DROP TABLE teams", { maxWrite = 29 }),
			"query too large: it changes more than 29 rows"
		)
		same("which drops nothing", texts(list), before)
		same("and at it", errorOf(db, "DROP TABLE teams", { maxWrite = 30 }), "no error")
		same("which deletes the children", rows(db, "SELECT count(*) FROM members"), "0")
	end
	do
		local s1, s2, s3 = storage(), storage(), storage()
		local list = { s1, s2, s3 }
		local db = over(list)
		run(
			db,
			"CREATE TABLE teams (id INTEGER PRIMARY KEY)",
			HAND .. CASCADES,
			"CREATE TABLE items (id INTEGER PRIMARY KEY, member INTEGER REFERENCES members "
				.. CASCADES,
			"INSERT INTO teams VALUES (1), (2)"
		)
		fillMembers(db, 20000)
		run(db, "INSERT INTO items SELECT id, id FROM members")
		local before = texts(list)
		for _, open in { false, true } do
			for _, sql in
				{
					"DELETE FROM teams WHERE id = 1",
					"UPDATE teams SET id = 5 WHERE id = 1",
					"UPDATE OR FAIL teams SET id = 5 WHERE id = 1",
					"INSERT OR REPLACE INTO teams VALUES (1)",
					"DROP TABLE teams",
				}
			do
				if open then
					if string.find(sql, "DROP") then
						continue
					end
					run(db, "BEGIN", "INSERT INTO teams VALUES (3)")
				end
				local e = errorOf(db, sql, { maxTime = 4 })
				local label = (if open then "in a transaction, " else "") .. sql
				check(
					"out of time: " .. label,
					string.find(e, "^query too large: it ran longer than 4 ms") ~= nil,
					e
				)
				same(
					"out of time, nothing changed: " .. label,
					rows(db, "SELECT count(*), min(team), max(team) FROM members")
						.. "|"
						.. rows(db, "SELECT * FROM teams"),
					"20000,1,1|1;2" .. (if open then ";3" else "")
				)
				if open then
					run(db, "ROLLBACK")
				end
				same("out of time, nothing written: " .. label, texts(list), before)
			end
		end
		run(db, "DELETE FROM teams WHERE id = 1")
		same("with time", rows(db, "SELECT count(*) FROM items"), "0")
	end
	do
		local db = Database.memory()
		run(
			db,
			"CREATE TABLE tree (id INTEGER PRIMARY KEY, up INTEGER REFERENCES tree " .. CASCADES
		)
		local fill = "INSERT INTO tree SELECT i, nullif(i - 1, 0) FROM k"
		run(db, chain(1001) .. fill)
		local deep = "too many levels of trigger recursion\n"
			.. "the statement changes a chain of more than 1000 rows that point at each other"
		fails("a chain too long", db, "DELETE FROM tree WHERE id = 1", deep)
		fails("under OR REPLACE", db, "INSERT OR REPLACE INTO tree VALUES (1, NULL)", deep)
		same("deletes nothing", rows(db, "SELECT count(*) FROM tree"), "1001")
		local _, r = db:try("DELETE FROM tree WHERE id = 2 RETURNING id")
		same("the longest", `{r.changes} {#r.data}`, "1 1")
		same("goes whole", rows(db, "SELECT id FROM tree"), "1")
		run(
			db,
			"INSERT INTO tree SELECT id + 1, id FROM tree",
			"UPDATE tree SET id = 7 WHERE id = 1"
		)
		same("a key changed", rows(db, "SELECT id, up FROM tree"), "2,7;7,NULL")
		-- a long list of children isn't deep
		run(db, "DELETE FROM tree", "INSERT INTO tree VALUES (1, 1)")
		run(db, chain(5000) .. "INSERT INTO tree SELECT i + 1, 1 FROM k")
		run(db, "DELETE FROM tree WHERE id = 1")
		same("many children of one row", rows(db, "SELECT count(*) FROM tree"), "0")
	end

	-- what an action's own rows break undoes the statement, whatever OR says
	do
		local s1, s2 = storage(), storage()
		local list = { s1, s2 }
		local db = over(list)
		run(
			db,
			"CREATE TABLE teams (id INTEGER PRIMARY KEY, name TEXT)",
			"CREATE TABLE members (id INTEGER PRIMARY KEY, team INTEGER CONSTRAINT low "
				.. "CHECK (team < 100) REFERENCES teams ON UPDATE CASCADE ON DELETE CASCADE)",
			"INSERT INTO teams VALUES (1, 'a'), (2, 'b'), (3, 'c')",
			"INSERT INTO members VALUES (1, 1), (2, 2), (3, 3)"
		)
		local before = texts(list)
		for _, mode in { "", "ABORT", "FAIL", "IGNORE", "REPLACE", "ROLLBACK" } do
			mode = if mode == "" then "" else `OR {mode} `
			local sql = `UPDATE {mode}teams SET id = id * 50 WHERE id IN (1, 2)`
			fails("a child's CHECK: " .. sql, db, sql, "CHECK constraint failed: low")
			same("nothing changed: " .. sql, texts(list), before)
			run(db, "BEGIN", "INSERT INTO teams VALUES (4, 'd')")
			fails("in a transaction: " .. sql, db, sql, "CHECK constraint failed: low")
			run(db, "COMMIT", "DELETE FROM teams WHERE id = 4")
			same("which stays open: " .. sql, rows(db, "SELECT count(*) FROM teams"), "3")
			before = texts(list)
			-- the statement's own constraint still follows the clause
			if mode == "OR FAIL " then
				fails(
					"its own: " .. sql,
					db,
					"UPDATE OR FAIL teams SET id = CASE id WHEN 1 THEN 9 ELSE 3 END",
					"UNIQUE constraint failed: teams.id"
				)
				same("its own: rows before it stay", rows(db, "SELECT team FROM members"), "9;2;3")
				run(db, "UPDATE teams SET id = 1 WHERE id = 9")
				before = texts(list)
			end
		end
	end

	-- UPDATE OR REPLACE, whose actions reach the row it changes: SQLite would leave a row that
	-- points at nothing
	do
		local db = Database.memory()
		run(
			db,
			"CREATE TABLE tree (id INTEGER PRIMARY KEY, up INTEGER REFERENCES tree "
				.. "ON DELETE SET NULL, k TEXT UNIQUE)",
			"INSERT INTO tree VALUES (1, NULL, 'a'), (2, 1, 'b')"
		)
		has(
			"OR REPLACE and SET NULL on the row itself",
			db,
			"UPDATE OR REPLACE tree SET k = 'a' WHERE id = 2",
			FAILED
		)
		same("changes nothing", rows(db, "SELECT * FROM tree"), "1,NULL,a;2,1,b")
	end

	-- RESTRICT comes before any action, whichever table was made first
	do
		for _, first in { 1, 2 } do
			local db = Database.memory()
			local tables = {
				"CREATE TABLE a (n INTEGER REFERENCES teams ON DELETE RESTRICT)",
				"CREATE TABLE b (n INTEGER NOT NULL REFERENCES teams ON DELETE SET NULL)",
			}
			run(db, TEAMS, tables[first], tables[3 - first], "INSERT INTO teams VALUES (1, 'a')")
			run(db, "INSERT INTO a VALUES (1)", "INSERT INTO b VALUES (1)")
			fails(
				`RESTRICT first: {first}`,
				db,
				"DELETE FROM teams",
				FAILED .. "\na (n) still points at teams (id)"
			)
			run(db, "DELETE FROM a")
			fails(`and then: {first}`, db, "DELETE FROM teams", "NOT NULL constraint failed: b.n")
		end
	end

	-- tables further on that are locked, can't be read, or aren't wired
	do
		local list = { storage(), storage(), storage() }
		local db, other = over(list), over(list)
		run(
			db,
			"CREATE TABLE teams (id INTEGER PRIMARY KEY)",
			HAND .. CASCADES,
			"CREATE TABLE items (id INTEGER PRIMARY KEY, member INTEGER REFERENCES members "
				.. CASCADES,
			"INSERT INTO teams VALUES (1), (2)",
			"INSERT INTO members VALUES (1, 1)",
			"INSERT INTO items VALUES (1, 1), (2, NULL)"
		)
		run(other, "BEGIN", "DELETE FROM items WHERE id = 2")
		has("a locked grandchild", db, "DELETE FROM teams WHERE id = 1", "changed table items")
		has("a locked grandchild: DROP", db, "DROP TABLE teams", "changed table items")
		run(other, "ROLLBACK")
		local good = list[3]:text()
		local before = rows(db, "SELECT * FROM members")
		list[3]:put(0, (string.gsub(good, "needs fkey", "needs fkey later")))
		for _, fresh in { false, true } do
			if fresh then
				Database.forget(list[3].key)
			end
			has(
				"a grandchild that can't be read",
				db,
				"DELETE FROM teams WHERE id = 1",
				"can't read table items"
			)
			same("deletes nothing", rows(db, "SELECT * FROM members"), before)
			-- one that nothing points at yet is no matter
			run(db, "INSERT INTO teams VALUES (5)", "DELETE FROM teams WHERE id = 5")
		end
		list[3]:put(0, good)
		-- without its gate, a grandchild keeps its rows
		local two = over({ list[1], list[2] })
		run(two, "DELETE FROM teams WHERE id = 1")
		same("one that isn't wired", rows(db, "SELECT * FROM items"), "1,1;2,NULL")
		same("the others are gone", rows(db, "SELECT count(*) FROM members"), "0")
		-- a child that is alone, and one in another database
		run(
			db,
			"DELETE FROM items",
			"INSERT INTO members VALUES (1, 2)",
			"INSERT INTO items VALUES (1, 1)"
		)
		run(alone(list[1], { list[1] }, list), "DELETE FROM teams WHERE id = 2")
		same("alone, a parent's cascade", rows(db, "SELECT count(*) FROM items"), "0")
	end

	-- storages that refuse a write: all tables change or none
	do
		local list = { storage(), storage(), storage() }
		local db = over(list)
		run(
			db,
			"CREATE TABLE teams (id INTEGER PRIMARY KEY)",
			HAND .. CASCADES,
			"CREATE TABLE items (id INTEGER PRIMARY KEY, member INTEGER REFERENCES members "
				.. CASCADES,
			"INSERT INTO teams VALUES (1), (2)",
			"INSERT INTO members VALUES (1, 1), (2, 2)",
			"INSERT INTO items VALUES (1, 1), (2, 2)"
		)
		local function state(): string
			return rows(db, "SELECT * FROM teams")
				.. "|"
				.. rows(db, "SELECT * FROM members")
				.. "|"
				.. rows(db, "SELECT * FROM items")
		end
		local before, was = texts(list), state()
		for i, s in list do
			for _, sql in
				{
					"DELETE FROM teams WHERE id = 1",
					"INSERT OR REPLACE INTO teams VALUES (1)",
					"DROP TABLE teams",
				}
			do
				local real = s.writeAll
				s.writeAll = function(self, entries)
					s.writeAll = real
					error("the storage refused the write", 0)
				end
				fails(`table {i} refuses: {sql}`, db, sql, "the storage refused the write")
				s.writeAll = real
				same(`table {i} refuses, as before: {sql}`, texts(list), before)
				same(`table {i} refuses, read again: {sql}`, state(), was)
			end
		end
		run(db, "DROP TABLE teams")
		same("and then", rows(db, "SELECT * FROM members") .. rows(db, "SELECT * FROM items"), "")
		check("the dropped table's storage is empty", next(list[1]:readAll()) == nil)
	end

	-- a CHECK with REGEXP in a table that only an action changes
	do
		local db = Database.memory()
		run(db, "CREATE TABLE teams (name TEXT PRIMARY KEY, n INTEGER UNIQUE)")
		local made, noRegex = db:try(
			"CREATE TABLE members (id INTEGER PRIMARY KEY, team TEXT DEFAULT 'none' "
				.. "CONSTRAINT letters CHECK (team REGEXP '^[a-z]+$') REFERENCES teams "
				.. "ON UPDATE CASCADE ON DELETE SET DEFAULT)"
		)
		check(
			"a CHECK with REGEXP needs only the regex mod",
			made or string.find(noRegex, "regex", 1, true) ~= nil,
			tostring(noRegex)
		)
		if made then
			run(db, "INSERT INTO teams VALUES ('red', 1), ('blue', 2), ('none', 3)")
			local ok = db:try("INSERT INTO members VALUES (1, 'red'), (2, 'blue')")
			if ok then
				run(db, "UPDATE teams SET name = 'green' WHERE name = 'red'")
				same("REGEXP in an action", rows(db, "SELECT team FROM members"), "green;blue")
				local letters = "CHECK constraint failed: letters"
				for _, sql in
					{
						"UPDATE teams SET name = 'x1' WHERE n = 1",
						"UPDATE OR FAIL teams SET name = name || n",
						"INSERT INTO teams VALUES ('blue', 5) ON CONFLICT (name) "
							.. "DO UPDATE SET name = 'b 2'",
						"UPDATE teams SET name = 'x1' WHERE name REGEXP '^g'",
					}
				do
					fails("REGEXP in an action: " .. sql, db, sql, letters)
				end
				local _, r = db:try("INSERT OR REPLACE INTO teams VALUES ('green', 2) RETURNING n")
				same("OR REPLACE runs once", `{r.changes} {#r.data}`, "1 1")
				same("with its actions", rows(db, "SELECT team FROM members"), "none;none")
				same("and its rows", rows(db, "SELECT name FROM teams ORDER BY n"), "green;none")
				local e = errorOf(
					db,
					"UPDATE teams SET name = 'white' WHERE n = 3",
					{ maxRegexSteps = 1 }
				)
				check("the steps are limited", string.find(e, "too large", 1, true) ~= nil, e)
			end
		end
	end

	-- wide keys, within the time limit --------------------------------------------------------
	do
		local list = {}
		for i = 1, 8 do
			list[i] = storage()
		end
		local db = over(list)
		run(db, "CREATE TABLE p (id INTEGER PRIMARY KEY, a TEXT, b TEXT, UNIQUE (a, b))")
		for i = 2, 8 do
			local cols, keys = {}, {}
			for k = 1, 8 do
				table.insert(cols, `a{k} TEXT, b{k} TEXT`)
				table.insert(
					keys,
					`FOREIGN KEY (a{k}, b{k}) REFERENCES p (a, b) `
						.. "ON DELETE CASCADE ON UPDATE CASCADE"
				)
			end
			run(db, `CREATE TABLE c{i} ({table.concat(cols, ", ")}, {table.concat(keys, ", ")})`)
		end
		local long = string.rep(",%", 3500)
		run(
			db,
			"WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 100) "
				.. `INSERT INTO p SELECT i, '{long}', i FROM n`
		)
		for _, sql in { "DELETE FROM p", "UPDATE p SET b = b || 'x'", "UPDATE p SET a = b" } do
			local t0 = os.clock()
			local ok, e = db:try(sql, nil, { maxTime = 4 })
			local ms = (os.clock() - t0) * 1000
			check(
				"wide keys: in time or stopped: " .. sql,
				ms < 40 and (ok or string.find(e, "ran longer than 4 ms", 1, true) ~= nil),
				`{ms} ms: {e}`
			)
		end
		local left = rows(db, "SELECT count(*) FROM p")
		check("and all is as it was, or done", left == "100" or left == "0", left)
	end
	do
		-- keys of more columns than a table can have
		local many = string.rep("a, ", 64) .. "a"
		local why = "too many columns in a key: the most is 64"
		local db = Database.memory()
		run(db, "CREATE TABLE t (a INTEGER)")
		for _, sql in
			{
				`CREATE TABLE u (a INTEGER, UNIQUE ({many}))`,
				`CREATE TABLE u (a INTEGER, PRIMARY KEY ({many}))`,
				`CREATE TABLE u (a INTEGER, FOREIGN KEY ({many}) REFERENCES t ({many}))`,
				`CREATE INDEX i ON t ({many})`,
			}
		do
			fails("a long key: " .. string.sub(sql, 1, 40), db, sql, why)
		end
		local names = string.rep("a,", 60000) .. "a"
		for _, line in
			{ `fkey p {names}\nfkey q {names}`, `unique {(string.gsub(names, ",", " "))}` }
		do
			local s = Database.memoryStorage()
			s:set(0, `db5 t 1\nneeds fkey\ncol a INTEGER\n{line}`)
			local t0 = os.clock()
			local seen = Database.inspect(s)
			local ms = (os.clock() - t0) * 1000
			check(
				"a long key in a header is refused",
				seen.status == "bad" and ms < 60,
				`{seen.status} {ms} ms`
			)
		end
	end
	do
		-- keys of texts that hold what separates them
		local db = Database.memory()
		run(db, "CREATE TABLE t (a TEXT, b TEXT, UNIQUE (a, b))")
		local ok = db:try("INSERT INTO t VALUES (?, ?), (?, ?), (?, ?)", {
			"x\31s1:y",
			"z",
			"x",
			"y\31s1:z",
			"",
			"x\31",
		})
		check("texts with separators in them are told apart", ok)
	end

	-- a table whose storage turned unreadable, or that comes and goes ----------------------------
	for name, spoil in
		{
			["a text key"] = function(entries)
				entries.x = "y"
			end,
			["a value that isn't text"] = function(entries)
				entries[7] = 5
			end,
		}
	do
		local map = { value = {} }
		local db = over({ storage(), storage(Database.mapStorage(map)) })
		run(
			db,
			TEAMS,
			MEMBERS,
			"INSERT INTO teams VALUES (1, 'a'), (2, 'b')",
			"INSERT INTO members VALUES (1, 1)"
		)
		local good = map.value
		local entries = table.clone(good)
		spoil(entries)
		map.value = entries
		has(name .. ": a delete", db, "DELETE FROM teams", "can't read table members")
		map.value = good
		run(db, "DELETE FROM teams WHERE id = 2")
		has(name .. ": once it is fixed", db, "DELETE FROM teams", FAILED)
	end
	do
		-- a child that a failed statement forgot, and then lost its header or got another text
		for name, text in { ["no header"] = false, ["another text"] = "junk" } do
			for _, forgets in { true, false } do
				local s1, s2 = storage(), storage()
				local db = over({ s1, s2 })
				run(
					db,
					TEAMS,
					"CREATE TABLE members (id INTEGER PRIMARY KEY, "
						.. "team INTEGER REFERENCES teams ON DELETE CASCADE)",
					"INSERT INTO teams VALUES (1, 'a'), (2, 'b')",
					"INSERT INTO members VALUES (1, 1)"
				)
				if forgets then
					local sql = "ALTER TABLE members ADD COLUMN x INTEGER DEFAULT 1 CHECK (x > 5)"
					fails(name .. ": a statement that fails", db, sql, "CHECK constraint failed")
				end
				local good = s2:text()
				s2:put(0, text or nil)
				has(name .. ": a delete", db, "DELETE FROM teams", "can't read table members")
				s2:put(0, good)
				run(db, "DELETE FROM teams WHERE id = 1")
				same(name .. ": and once it is back", rows(db, "SELECT * FROM members"), "")
				-- a table that is gone counts no more
				run(db, "DROP TABLE members", "DELETE FROM teams")
			end
		end
	end
	do
		-- a table written from outside before the one of its name that was in use
		local a, b = storage(), storage()
		local db, front = over({ a, b }), over({ a })
		db:try("SELECT 1 FROM one")
		front:try("SELECT 1 FROM one")
		local other = Database.memoryStorage()
		Database.open({ storage = other })
			:exec("CREATE TABLE one (n INTEGER); INSERT INTO one VALUES (1)")
		run(over({ b }), "CREATE TABLE one (n INTEGER)", "INSERT INTO one VALUES (2)")
		same("the only one of its name", rows(db, "SELECT n FROM one"), "2")
		for k, v in other:readAll() do
			a:put(k, v)
		end
		run(front, "SELECT * FROM one")
		same("one before it, once it was read", rows(db, "SELECT n FROM one"), "1")
		-- renamed from outside, and back
		local text = a:text()
		a:put(0, (string.gsub(text, " one ", " two ")))
		run(front, "SELECT * FROM two")
		same("the other once it has another name", rows(db, "SELECT n FROM one"), "2")
		a:put(0, text)
		run(front, "SELECT * FROM one")
		same("and the first again", rows(db, "SELECT n FROM one"), "1")
	end
	do
		-- a child without a header that is also too large
		local s1, s2 = storage(), storage()
		local db = over({ s1, s2 })
		run(
			db,
			TEAMS,
			MEMBERS,
			"INSERT INTO teams VALUES (1, 'a')",
			"INSERT INTO members VALUES (1, 1)"
		)
		s2:put(0, nil)
		s2:put(5, string.rep("x", 5000000))
		for _ = 1, 2 do
			has("no header and too large", db, "DELETE FROM teams", "can't read table members")
		end
	end
	do
		-- two tables of one name: the second counts once the first is gone, for each database
		local a, b, c = storage(), storage(), storage()
		local all, first, rest = over({ a, b, c }), over({ a }), over({ b, c })
		run(all, "SELECT 1")
		run(
			rest,
			"CREATE TABLE teams (id INTEGER PRIMARY KEY)",
			"CREATE TABLE members (id INTEGER PRIMARY KEY, team INTEGER REFERENCES teams)"
		)
		run(first, "CREATE TABLE members (other TEXT)")
		fails("the first of a name", all, "SELECT team FROM members", "no such column: team")
		run(first, "DROP TABLE members")
		run(all, "INSERT INTO teams VALUES (1)", "INSERT INTO members VALUES (1, 1)")
		has("the second once it is gone", all, "DELETE FROM teams", FAILED)
	end
	do
		-- a table alone can't take the name of another that its database holds
		local x, y = storage(), storage()
		local db = over({ x, y })
		run(db, TEAMS, MEMBERS, "INSERT INTO teams VALUES (1, 'a')")
		local alone = Database.open({
			storage = x,
			around = function()
				return { { x, y } }
			end,
		})
		local want = "there is already another table or index with this name: members"
		fails(
			"a table alone takes no name of another",
			alone,
			"ALTER TABLE teams RENAME TO members",
			want
		)
		run(alone, "ALTER TABLE teams RENAME TO crews")
		run(db, "INSERT INTO members VALUES (1, 1)")
		has("and any other", db, "DELETE FROM crews", FAILED)
	end

	-- what differs from SQLite on purpose --------------------------------------------------------
	do
		local db = Database.memory()
		run(db, TEAMS)
		for _, c in
			{
				{ "MATCH FULL", "only MATCH SIMPLE is supported" },
				{ "MATCH PARTIAL", "only MATCH SIMPLE is supported" },
				{
					"DEFERRABLE INITIALLY DEFERRED",
					"DEFERRABLE INITIALLY DEFERRED is not supported",
				},
			}
		do
			fails(
				"refused: " .. c[1],
				db,
				`CREATE TABLE a (n INTEGER REFERENCES teams {c[1]})`,
				c[2]
			)
			fails(
				"refused in FOREIGN KEY: " .. c[1],
				db,
				`CREATE TABLE a (n INTEGER, FOREIGN KEY (n) REFERENCES teams {c[1]})`,
				c[2]
			)
		end
	end
end
