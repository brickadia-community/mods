--!nonstrict
-- Checks of how many rows a query visits, which SQLite can't answer: through a table that joins
-- two others, as in the docs' section on many-to-many tables, and for IN (SELECT ...), which
-- looks its rows up when nothing else narrows them; and what a lookup must not change: the order
-- of the rows, and when an error in the subquery counts. check(name, ok, detail) counts each
-- check.

local Database = require("../api")

return function(check: (string, any, any?) -> any)
	local function run(db, ...: string)
		for _, sql in { ... } do
			local ok, r = db:try(sql)
			check("runs: " .. sql, ok, tostring(r))
		end
	end
	local function text(r): string
		local out = {}
		for i, row in r.data do
			local cells = {}
			for j, v in row do
				cells[j] = if v == Database.NULL then "NULL" else tostring(v)
			end
			out[i] = table.concat(cells, ",")
		end
		return table.concat(out, ";")
	end
	-- Checks how many rows sql visits, and its rows as text or, for a number, how many there
	-- are or how many it changes.
	local function visits(db, sql: string, scanned: number, want: any)
		local ok, r = db:try(sql)
		check("works: " .. sql, ok, tostring(r))
		if not ok then
			return
		end
		check("rows visited: " .. sql, r.scanned == scanned, tostring(r.scanned))
		local got = if type(want) == "string"
			then text(r)
			elseif string.find(sql, "^SELECT") then #r.data
			else r.changes
		check("result: " .. sql, got == want, tostring(got))
	end
	local function fails(db, sql: string, want: string, options: any?)
		local ok, r = db:try(sql, nil, options)
		check(
			"fails: " .. sql,
			not ok and string.find(tostring(r), want, 1, true) ~= nil,
			tostring(if ok then "no error" else r)
		)
	end
	local function count(n: number): string
		return `WITH RECURSIVE k(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM k WHERE i < {n}) `
	end

	-- many-to-many tables: 200 students in 3 of the 40 courses each, 15 students in each course
	do
		local db = Database.memory()
		run(
			db,
			"CREATE TABLE students (id INTEGER PRIMARY KEY, name TEXT UNIQUE)",
			"CREATE TABLE courses (id INTEGER PRIMARY KEY, title TEXT)",
			"CREATE TABLE enrollments ("
				.. "student_id INTEGER NOT NULL REFERENCES students ON DELETE CASCADE, "
				.. "course_id INTEGER NOT NULL REFERENCES courses ON DELETE CASCADE, "
				.. "PRIMARY KEY (student_id, course_id))",
			count(200) .. "INSERT INTO students SELECT i, 's' || i FROM k",
			count(40) .. "INSERT INTO courses SELECT i, 'c' || i FROM k",
			count(600)
				.. "INSERT INTO enrollments SELECT (i - 1) % 200 + 1, "
				.. "((i - 1) % 200 + (i - 1) / 200 * 7) % 40 + 1 FROM k"
		)
		visits(
			db,
			"SELECT c.title FROM enrollments e JOIN courses c ON c.id = e.course_id "
				.. "WHERE e.student_id = 1",
			3 + 3,
			"c1;c8;c15"
		)
		visits(
			db,
			"SELECT s.name FROM enrollments e JOIN students s ON s.id = e.student_id "
				.. "WHERE e.course_id = 1",
			15 + 15,
			15
		)
		visits(
			db,
			"SELECT c.title FROM students s JOIN enrollments e ON e.student_id = s.id "
				.. "JOIN courses c ON c.id = e.course_id WHERE s.name = 's1'",
			1 + 3 + 3,
			"c1;c8;c15"
		)
		visits(
			db,
			"SELECT c.title FROM courses c JOIN enrollments e ON e.course_id = c.id "
				.. "WHERE e.student_id = 1",
			40 + 600,
			"c1;c8;c15"
		)
		visits(
			db,
			"SELECT name FROM students "
				.. "WHERE id IN (SELECT student_id FROM enrollments WHERE course_id = 1)",
			15 + 15,
			15
		)
		visits(
			db,
			"SELECT title FROM courses "
				.. "WHERE id IN (SELECT course_id FROM enrollments WHERE student_id = 1)",
			3 + 3,
			"c1;c8;c15"
		)
		visits(
			db,
			"SELECT c.title, count(e.student_id) AS students FROM courses c "
				.. "LEFT JOIN enrollments e ON e.course_id = c.id GROUP BY c.id",
			40 + 600,
			40
		)
		visits(
			db,
			"SELECT s.name, count(e.course_id) AS courses FROM students s "
				.. "LEFT JOIN enrollments e ON e.student_id = s.id GROUP BY s.id",
			200 + 600,
			200
		)
		visits(db, "SELECT count(*) FROM enrollments WHERE course_id = 1", 15, "15")
		local add = "INSERT OR IGNORE INTO enrollments (student_id, course_id) VALUES (1, 2)"
		visits(db, add, 0, 1)
		visits(db, add, 0, 0)
		run(db, "ALTER TABLE enrollments ADD COLUMN grade INTEGER")
		visits(
			db,
			"INSERT INTO enrollments (student_id, course_id, grade) VALUES (1, 2, 5) "
				.. "ON CONFLICT (student_id, course_id) DO UPDATE SET grade = excluded.grade",
			0,
			1
		)
		visits(db, "DELETE FROM enrollments WHERE student_id = 1 AND course_id = 2", 4, 1)
		visits(db, "DELETE FROM students WHERE id = 1", 1, 1)
		visits(db, "SELECT count(*) FROM enrollments WHERE course_id = 1", 14, "14")
		visits(
			db,
			"DELETE FROM enrollments WHERE student_id IN "
				.. "(SELECT id FROM students WHERE name IN ('s2', 's3'))",
			2 + 6,
			6
		)
		visits(
			db,
			"UPDATE enrollments SET grade = 1 WHERE course_id IN "
				.. "(SELECT course_id FROM enrollments WHERE student_id = 4)",
			3 + 45,
			45
		)
	end

	-- IN (SELECT ...): t has 100 rows, with 10 of each team; l has the lists
	local db = Database.memory()
	run(
		db,
		"CREATE TABLE t (id INTEGER PRIMARY KEY, name TEXT UNIQUE, team INTEGER, n INTEGER, "
			.. "ok BOOLEAN)",
		"CREATE INDEX t_team ON t (team)",
		"CREATE INDEX t_ok ON t (ok)",
		"CREATE TABLE l (id INTEGER PRIMARY KEY, i INTEGER, r REAL, s TEXT, b BOOLEAN)",
		count(100) .. "INSERT INTO t SELECT i, 'n' || i, i % 10, i, i > 95 FROM k",
		"INSERT INTO l VALUES (1, 9, 9.0, 'n9', TRUE), (2, 3, 3.0, 'n3', NULL), "
			.. "(3, 9, 3.0, 'n3', NULL), (4, NULL, NULL, NULL, TRUE), (5, 500, 2.5, 'x', TRUE)"
	)
	local LIST = "(SELECT i FROM l WHERE id < 6)"
	visits(db, `SELECT id FROM t WHERE id IN {LIST}`, 5 + 2, "3;9")
	visits(db, `SELECT id FROM t WHERE team IN {LIST} AND n < 20`, 5 + 20, "3;9;13;19")
	visits(db, "SELECT id FROM t WHERE name IN (SELECT s FROM l WHERE id < 6)", 5 + 2, "3;9")
	visits(db, "SELECT id FROM t WHERE ok IN (SELECT b FROM l WHERE id < 6)", 5 + 5, 5)
	visits(db, "SELECT id FROM t WHERE id IN (SELECT i FROM l WHERE id > 9)", 0, "")
	visits(
		db,
		"SELECT id FROM t WHERE id IN (WITH w(v) AS (SELECT i FROM l) SELECT v FROM w)",
		5 + 5 + 2,
		"3;9"
	)
	visits(db, `SELECT id AS z FROM t AS a WHERE z IN {LIST}`, 5 + 2, "3;9")
	visits(
		db,
		`SELECT l.id, t.id FROM l LEFT JOIN t ON t.id IN {LIST} AND t.n = l.id`,
		5 + 5 + 5 * 2,
		"1,NULL;2,NULL;3,3;4,NULL;5,NULL"
	)
	-- the list is made once, whatever asks for it, and so are the rows it finds
	visits(
		db,
		`SELECT l.id, t.id FROM l JOIN t ON t.id IN {LIST} AND t.n > l.i WHERE l.id < 4`,
		3 + 5 + 3 * 2,
		"2,9"
	)
	visits(
		db,
		`SELECT id, (SELECT count(*) FROM t WHERE t.id IN {LIST} AND t.n > l.i) FROM l `
			.. "WHERE id < 3",
		2 + 5 + 2 * 2,
		"1,0;2,1"
	)

	-- something else narrows the rows: the IN only checks them
	visits(db, `SELECT id FROM t WHERE team = 9 AND id IN {LIST}`, 10 + 5, "9")
	visits(db, `SELECT id FROM t WHERE id IN {LIST} AND team = 9`, 10 + 5, "9")
	visits(db, `SELECT id FROM t WHERE id BETWEEN 1 AND 5 AND id IN {LIST}`, 5 + 5, "3")
	visits(db, `SELECT id FROM t WHERE id IN {LIST} AND id > 95`, 5 + 5, "")
	visits(db, `SELECT id FROM t WHERE team IN (3, 4) AND id IN {LIST}`, 20 + 5, "3")

	-- every row is read: what an index can't answer
	for _, c in
		{
			{ `id NOT IN {LIST}`, 5, "" },
			{ `id IN {LIST} OR id = 1`, 5, "1;3;9" },
			{ `NOT (id NOT IN {LIST})`, 5, "3;9" },
			{ `+id IN {LIST}`, 5, "3;9" },
			{ `n IN {LIST}`, 5, "3;9" },
			{ "id IN (SELECT i + 0 FROM l)", 5, "3;9" },
			{ "id IN (SELECT r FROM l)", 5, "3;9" },
			{ "name IN (SELECT i FROM l)", 5, "" },
			{
				"id IN (SELECT i FROM l WHERE id < 2 UNION SELECT i FROM l WHERE id = 2)",
				1 + 1,
				"3;9",
			},
		}
	do
		visits(db, "SELECT id FROM t WHERE " .. c[1], 100 + c[2], c[3])
	end
	visits(
		db,
		"SELECT id FROM t WHERE id IN (SELECT i FROM l WHERE l.id = t.team)",
		-- a team that has a list visits its one row, once for each team
		100 + 5,
		""
	)

	-- up to a quarter of the rows is looked up
	visits(db, "SELECT id FROM t WHERE id IN (SELECT id FROM t WHERE id <= 25)", 25 + 25, 25)
	visits(db, "SELECT id FROM t WHERE id IN (SELECT id FROM t WHERE id <= 26)", 26 + 100, 26)
	visits(db, "SELECT id FROM t WHERE team IN (SELECT i FROM l WHERE id <= 2)", 2 + 20, 20)
	visits(db, "SELECT id FROM t WHERE team IN (SELECT id FROM l WHERE id <= 3)", 3 + 100, 30)

	-- the rows come in row id order, as when every row is read
	run(
		db,
		"CREATE TABLE o (id INTEGER PRIMARY KEY, i INTEGER)",
		"INSERT INTO o VALUES (1, 50), (2, 7), (3, 92), (4, 7), (5, 21)"
	)
	visits(db, "SELECT id FROM t WHERE id IN (SELECT i FROM o)", 5 + 4, "7;21;50;92")
	visits(db, "SELECT id FROM t WHERE id IN (SELECT i FROM o) LIMIT 2", 5 + 2, "7;21")
	visits(
		db,
		"SELECT group_concat(id) FROM t WHERE team IN (SELECT i % 5 FROM o WHERE id = 5)",
		1 + 100,
		"1,11,21,31,41,51,61,71,81,91"
	)
	visits(
		db,
		"SELECT group_concat(id) FROM t WHERE team IN (SELECT i FROM o WHERE id < 5)",
		4 + 10,
		"7,17,27,37,47,57,67,77,87,97"
	)
	visits(
		db,
		"SELECT count(*) FROM t WHERE id IN (SELECT id FROM t ORDER BY random() LIMIT 3)",
		100 + 100,
		"3"
	)

	-- an error in the subquery counts only when a row comes to it
	run(
		db,
		"CREATE TABLE bad (id INTEGER PRIMARY KEY, i INTEGER)",
		"INSERT INTO bad VALUES (1, 3), (2, -9223372036854775807 - 1)",
		"CREATE TABLE none (id INTEGER PRIMARY KEY)"
	)
	local BAD = "(SELECT i FROM bad WHERE abs(i) > 0)"
	local WHY = "integer overflow"
	visits(db, `SELECT id FROM t WHERE n < 0 AND id IN {BAD}`, 100, "")
	visits(db, `SELECT id FROM none WHERE id IN {BAD}`, 0, "")
	visits(db, `UPDATE t SET n = 0 WHERE n < 0 AND id IN {BAD}`, 100, 0)
	fails(db, `SELECT id FROM t WHERE id IN {BAD}`, WHY)
	fails(db, `SELECT id FROM t WHERE n = 50 AND id IN {BAD}`, WHY)
	fails(db, `DELETE FROM t WHERE id IN {BAD}`, WHY)
	fails(db, `UPDATE t SET n = 0 WHERE team IN {BAD}`, WHY)
	visits(db, "SELECT count(*), sum(n) FROM t", 100, "100,5050")
	-- so does its row limit
	local MANY = "query too large: it reads more than 120 rows"
	local TWICE = "(SELECT a.i FROM l a JOIN t b)"
	local ok, r = db:try(`SELECT id FROM t WHERE n < 0 AND id IN {TWICE}`, nil, { maxScan = 120 })
	check("a row limit that no row comes to", ok and r.scanned == 100, tostring(r))
	fails(db, `SELECT id FROM t WHERE id IN {TWICE}`, MANY, { maxScan = 120 })

	-- a value that a lookup works out isn't worked out again for the rows it finds
	run(
		db,
		"CREATE TABLE e (id INTEGER PRIMARY KEY, team INTEGER, n INTEGER)",
		"CREATE INDEX e_team ON e (team)",
		count(100) .. "INSERT INTO e SELECT i, i % 10, i FROM k"
	)
	local TOP = "(SELECT max(n) FROM e)"
	visits(db, `SELECT id FROM e WHERE id = {TOP}`, 100 + 1, "100")
	visits(db, `SELECT id FROM e WHERE {TOP} = id AND n > 5`, 100 + 1, "100")
	visits(db, `SELECT id FROM e WHERE id IN ({TOP}, 3)`, 100 + 2, "3;100")
	visits(db, `SELECT id FROM e WHERE team = (SELECT min(n) FROM e) AND id < 20`, 100 + 10, "1;11")
	visits(db, `SELECT id FROM e WHERE id >= {TOP}`, 100 + 1, "100")
	visits(db, `SELECT id FROM e WHERE id BETWEEN {TOP} - 1 AND {TOP}`, 200 + 2, "99;100")
	visits(db, `SELECT id FROM e WHERE id BETWEEN 'x' AND {TOP}`, 100 + 100, "")
	visits(db, `SELECT id FROM (SELECT id, {TOP} AS m FROM e WHERE id = m)`, 100 + 1 + 1, "100")
	visits(db, `UPDATE e SET team = team WHERE id = {TOP}`, 100 + 1, 1)
	visits(db, `DELETE FROM e WHERE id = {TOP} + 1`, 100, 0)
	visits(db, `SELECT a.id, b.id FROM e a JOIN e b ON b.id = {TOP} WHERE a.id < 3`, 102 + 2, 2)
	-- one in another: each is worked out once
	local inner = TOP
	for level = 2, 4 do
		inner = `(SELECT max(n) FROM e WHERE id <= {inner})`
		visits(db, `SELECT id FROM e WHERE id = {inner}`, 100 * level + 1, "100")
	end

	-- random() gives the lookup and the check of the row one number: always one row
	for _, sql in
		{
			"SELECT id FROM e WHERE id = abs(random()) % 100 + 1",
			"SELECT id FROM e WHERE id IN (abs(random()) % 100 + 1)",
			"SELECT id FROM e WHERE id = (SELECT abs(random()) % 100 + 1)",
			"SELECT id, abs(random()) % 100 + 1 AS r FROM e WHERE id = r",
			"SELECT id, id = abs(random()) % 100 + 1 AS hit FROM e WHERE hit",
			"UPDATE e SET n = n WHERE id = abs(random()) % 100 + 1",
		}
	do
		for _ = 1, 20 do
			visits(db, sql, 1, 1)
		end
	end
	local seen, kinds = {}, 0
	for _ = 1, 60 do
		local _, one = db:try("SELECT id FROM e WHERE id = abs(random()) % 100 + 1")
		local id = one.data[1] and one.data[1][1] or 0
		if not seen[id] then
			seen[id] = true
			kinds += 1
		end
	end
	check("random() finds many different rows", kinds > 10, tostring(kinds))

	-- ORDER BY the row id stops at the LIMIT, from either end
	visits(db, "SELECT id FROM e ORDER BY id LIMIT 3", 3, "1;2;3")
	visits(db, "SELECT id FROM e ORDER BY id DESC LIMIT 3", 3, "100;99;98")
	visits(db, "SELECT id FROM e ORDER BY rowid DESC LIMIT 2 OFFSET 3", 5, "97;96")
	visits(db, "SELECT id AS k, n FROM e ORDER BY k DESC, n LIMIT 1", 1, "100,100")
	visits(db, "SELECT n, id FROM e ORDER BY 2 DESC LIMIT 1", 1, "100,100")
	visits(db, "SELECT id FROM e WHERE n % 10 = 0 ORDER BY id DESC LIMIT 2", 11, "100;90")
	visits(db, "SELECT id FROM e WHERE team = 3 ORDER BY id DESC LIMIT 2", 2, "93;83")
	visits(db, "SELECT id FROM e WHERE id < 50 ORDER BY id DESC LIMIT 2", 2, "49;48")
	visits(db, "SELECT id FROM e ORDER BY id DESC LIMIT 0", 0, "")
	visits(db, "SELECT id FROM e WHERE id > 97 ORDER BY id DESC", 3, "100;99;98")
	visits(db, "SELECT (SELECT n FROM e ORDER BY id DESC LIMIT 1)", 1, "100")
	visits(db, "SELECT id FROM e ORDER BY n DESC LIMIT 2", 100, "100;99")
	visits(db, "SELECT id, team FROM e ORDER BY team DESC LIMIT 3", 100, "9,9;19,9;29,9")
	visits(db, "SELECT DISTINCT team FROM e ORDER BY id DESC LIMIT 2", 100, 2)
end
