-- Hand-written cases for the query gates: NULLs, missing columns, more than 8 columns,
-- more ? than parameters, the smallest and largest integers, statements that return no
-- rows, RETURNING, subqueries, compound selects, result column aliases in WHERE and ON,
-- CHECK constraints, foreign keys and their actions, a table that joins two others, errors, and
-- the transaction statements and statement lists only Lua runs.
return {
	tables = {
		"wide",
		"small",
		"checked",
		"teams",
		"members",
		"clubs",
		"players",
		"items",
		"students",
		"courses",
		"enrollments",
	},
	stmts = {
		{
			"CREATE TABLE wide (id INTEGER PRIMARY KEY, c2 TEXT, c3 INTEGER, c4 REAL, "
				.. "c5 TEXT, c6 INTEGER, c7 TEXT, c8 TEXT, c9 TEXT, c10 INTEGER)",
			nil,
		},
		{ "CREATE TABLE small (id INTEGER PRIMARY KEY, name TEXT UNIQUE, n INTEGER, x REAL)", nil },
		{
			"INSERT INTO wide VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
			{
				1i,
				"two",
				3i,
				4.5,
				"five",
				6i,
				"seven",
				"eight",
				"nine",
				10i,
			},
		},
		{ "INSERT INTO wide (c2, c3) VALUES (?, ?)", { "a", "5" } },
		{ "INSERT INTO wide (c2, c3, c4) VALUES (NULL, ?, ?)", { "7", "2.5" } },
		{
			"INSERT INTO wide (c9, c10) VALUES (?, ?)",
			{
				NULL,
				12i,
			},
		},
		{ "SELECT * FROM wide ORDER BY id", nil },
		{ "SELECT * FROM wide ORDER BY id DESC", nil },
		{ "SELECT c2, c3 FROM wide ORDER BY id", nil },
		{ "SELECT c9, c10, c2 FROM wide WHERE c9 IS NOT NULL", nil },
		{ "SELECT c2 FROM wide WHERE id = 999", nil },
		{ "SELECT c2, c3 FROM wide WHERE c3 > ?", { "100" } },
		{ "SELECT NULL, 1, NULL, 'x'", nil },
		{ "SELECT NULL", nil },
		{ "SELECT ?, ?, ?, ?, ?, ?, ?, ?, ?, ?", { "a", "b", "c" } },
		{
			"SELECT ?, ?, ?, ?, ?, ?, ?, ?, ?, ?",
			{ "1", "2", "3", "4", "5", "6", "7", "8", "9", "10" },
		},
		{ "SELECT ? IS NULL, ?9 IS NULL, ?8", { "", "2", "3", "4", "5", "6", "7", "8" } },
		{ "SELECT typeof(?1), typeof(?2), length(?1)", { "", NULL } },
		{ "SELECT ?2, ?1", { "first", "second" } },
		{ "SELECT :name, typeof(:name)", { name = "named" } },
		{ "SELECT 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11", nil },
		{ "SELECT 1.5, 'text', x'', true", nil },
		{ "SELECT -9223372036854775807 - 1, 9223372036854775807, -9007199254740993", nil },
		{ "SELECT * FROM nope", nil },
		{ "SELEC 1", nil },
		{ "SELECT 'é日😀', nope FROM wide", nil },
		{ "SELECT 'é日😀' FROM wide WHERE", nil },
		{ "", nil },
		{ "SELECT 1; SELECT 2", nil },
		{ "INSERT INTO small (name, n) VALUES (?, ?)", { "ExamplePlayer", "10" } },
		{ "INSERT INTO small (name, n) VALUES (?, ?)", { "ExamplePlayer", "11" } },
		{
			"INSERT OR IGNORE INTO small (name, n, x) VALUES (?, ?, ?)",
			{ "ExamplePlayer2", "-3", "0.25" },
		},
		{ "SELECT n, typeof(n), x, typeof(x), name FROM small ORDER BY id", nil },
		{ "SELECT name FROM small WHERE n > ?", { "5" } },
		{ "UPDATE small SET x = ? WHERE name = ?", { "1.5", "ExamplePlayer" } },
		{ "DELETE FROM small WHERE n = ?", { "999" } },
		{ "SELECT count(*), sum(n), max(x) FROM small", nil },
		{ "SELECT group_concat(name, ',') FROM small", nil },
		{ "SELECT name FROM small WHERE name = ?", { "nobody" } },
		{ "INSERT INTO small (name, n) VALUES ('ExamplePlayer3', 'not a number')", nil },
		{ "UPDATE small SET n = n + 1", nil },
		{ "SELECT id, name FROM small ORDER BY n DESC LIMIT 1", nil },
		{ "DELETE FROM small WHERE name = ?", { "ExamplePlayer2" } },
		{ "SELECT * FROM small", nil },
		{
			"INSERT INTO small (name, n) VALUES (?, ?), ('ExamplePlayer5', NULL) RETURNING *",
			{
				"ExamplePlayer4",
				7i,
			},
		},
		{ "INSERT OR IGNORE INTO small (name) VALUES ('ExamplePlayer4') RETURNING id", nil },
		{
			"UPDATE small SET n = coalesce(n, 0) + 1 WHERE n IS NULL OR n > 6 "
				.. "RETURNING name, n AS bumped",
			nil,
		},
		{ "DELETE FROM small WHERE name = 'ExamplePlayer5' RETURNING id, name, n, x", nil },
		{ "DELETE FROM small WHERE name = 'nobody' RETURNING *", nil },
		{
			"SELECT name, (SELECT count(*) FROM wide WHERE wide.c3 = small.n) "
				.. "FROM small ORDER BY id",
			nil,
		},
		{ "SELECT * FROM small WHERE n IN (SELECT c3 FROM wide) ORDER BY id", nil },
		{
			"SELECT * FROM small WHERE NOT EXISTS "
				.. "(SELECT 1 FROM wide WHERE wide.c3 = small.n) ORDER BY id",
			nil,
		},
		{
			"SELECT d.* FROM (SELECT c2, c3, c10 FROM wide WHERE c3 IS NOT NULL) AS d ORDER BY c3",
			nil,
		},
		{ "SELECT (SELECT c2, c3 FROM wide)", nil },
		{ "SELECT n FROM small UNION SELECT c3 FROM wide ORDER BY 1 DESC", nil },
		{ "SELECT name FROM small INTERSECT SELECT c2 FROM wide", nil },
		{ "SELECT n, name FROM small EXCEPT SELECT c3, c2 FROM wide LIMIT 2", nil },
		{
			"WITH RECURSIVE c(x) AS (SELECT 1 UNION SELECT x % 5 + 1 FROM c) "
				.. "SELECT x, hex(x), concat_ws('-', x, 'a'), char(64 + x) FROM c",
			nil,
		},
		{ "SELECT n FROM small UNION ALL SELECT c2, c3 FROM wide", nil },
		{ "SELECT c3 * 2 AS d, c2 FROM wide WHERE d > 6 ORDER BY id", nil },
		{
			"SELECT s.n + 1 AS k, w.c2 AS m FROM small s LEFT JOIN wide w ON w.c3 = k "
				.. "WHERE m IS NOT NULL OR k > 1",
			nil,
		},
		{ "SELECT name AS k FROM small WHERE EXISTS (SELECT 1 FROM wide WHERE c2 = k)", nil },
		{ "SELECT count(*) AS total FROM wide WHERE total > 1", nil },
		{
			"CREATE TABLE checked (id INTEGER PRIMARY KEY, n INTEGER CHECK (n > 0), "
				.. "t TEXT, CONSTRAINT short CHECK (length(t) < 5))",
			nil,
		},
		{ "INSERT INTO checked (n, t) VALUES (?, ?), (2, NULL)", { "1", "a" } },
		{ "INSERT INTO checked (n, t) VALUES (?, ?)", { "0", "a" } },
		{ "INSERT OR IGNORE INTO checked (n, t) VALUES (?, ?), (3, 'c')", { "0", "a" } },
		{ "UPDATE checked SET t = ? WHERE n = 1", { "too long" } },
		{ "SELECT * FROM checked ORDER BY id", nil },
		{
			"CREATE TABLE members (id INTEGER PRIMARY KEY, team INTEGER REFERENCES teams, "
				.. "captain INTEGER REFERENCES members ON DELETE RESTRICT)",
			nil,
		},
		{ "INSERT INTO members (team) VALUES (?)", { "1" } },
		{ "INSERT INTO members (team) VALUES (NULL) RETURNING *", nil },
		{ "CREATE TABLE teams (id INTEGER PRIMARY KEY, name TEXT)", nil },
		{ "INSERT INTO teams (name) VALUES (?), ('blue')", { "red" } },
		{ "INSERT INTO members (team, captain) VALUES (?, ?)", { "1", "2" } },
		{ "INSERT INTO members (team, captain) VALUES (?, ?)", { "3", "2" } },
		{ "INSERT OR IGNORE INTO members (team, captain) VALUES (?, ?)", { "1", "9" } },
		{ "UPDATE members SET team = ? WHERE id = 1", { "5" } },
		{ "UPDATE teams SET id = id + 5 RETURNING id", nil },
		{ "DELETE FROM teams WHERE name = ?", { "red" } },
		{ "DELETE FROM teams WHERE name = ?", { "blue" } },
		{ "DELETE FROM members WHERE id = 2", nil },
		{ "SELECT * FROM members ORDER BY id", nil },
		{ "ALTER TABLE teams RENAME COLUMN id TO nr", nil },
		{ "INSERT INTO members (team) VALUES (7)", nil },
		{ "DROP TABLE teams", nil },
		{ "CREATE TABLE clubs (id INTEGER PRIMARY KEY, name TEXT UNIQUE)", nil },
		{
			"CREATE TABLE players (id INTEGER PRIMARY KEY, club INTEGER REFERENCES clubs "
				.. "ON DELETE CASCADE ON UPDATE CASCADE, fan TEXT DEFAULT 'red' "
				.. "CHECK (length(fan) < 9) REFERENCES clubs (name) "
				.. "ON DELETE SET DEFAULT ON UPDATE CASCADE)",
			nil,
		},
		{
			"CREATE TABLE items (id INTEGER PRIMARY KEY, player INTEGER REFERENCES players "
				.. "ON DELETE SET NULL)",
			nil,
		},
		{ "INSERT INTO clubs VALUES (1, ?), (2, ?), (3, 'green')", { "red", "blue" } },
		{ "INSERT INTO players VALUES (1, 1, ?), (2, 2, ?), (3, 2, 'red')", { "blue", "red" } },
		{ "INSERT INTO items (player) VALUES (1), (2), (3), (NULL)", nil },
		{ "UPDATE clubs SET id = id + ? RETURNING *", { "5" } },
		{ "SELECT * FROM players ORDER BY id", nil },
		{ "UPDATE clubs SET name = ? WHERE id = 7", { "navy" } },
		{ "UPDATE OR IGNORE clubs SET name = ? WHERE id = 7", { "much too long" } },
		{ "SELECT * FROM players ORDER BY id", nil },
		{ "DELETE FROM clubs WHERE id = ? RETURNING name", { "7" } },
		{ "SELECT * FROM players ORDER BY id", nil },
		{ "SELECT * FROM items ORDER BY id", nil },
		{ "INSERT OR REPLACE INTO clubs VALUES (?, 'black')", { "6" } },
		{ "INSERT OR REPLACE INTO clubs VALUES (8, 'red')", nil },
		{ "DROP TABLE clubs", nil },
		{ "SELECT count(*) FROM players", nil },
		{ "SELECT * FROM items ORDER BY id", nil },
		{ "CREATE TABLE late (n INTEGER REFERENCES teams ON DELETE SET)", nil },
		{ "CREATE TABLE students (id INTEGER PRIMARY KEY, name TEXT)", nil },
		{ "CREATE TABLE courses (id INTEGER PRIMARY KEY, title TEXT)", nil },
		{
			"CREATE TABLE enrollments ("
				.. "student_id INTEGER NOT NULL REFERENCES students ON DELETE CASCADE, "
				.. "course_id INTEGER NOT NULL REFERENCES courses ON DELETE CASCADE, "
				.. "grade INTEGER, PRIMARY KEY (student_id, course_id))",
			nil,
		},
		{
			"WITH RECURSIVE k(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM k WHERE i < 40) "
				.. "INSERT INTO students SELECT i, 's' || i FROM k",
			nil,
		},
		{ "INSERT INTO courses VALUES (1, ?), (2, ?), (3, 'Flying')", { "Masonry", "Wiring" } },
		{
			"INSERT INTO enrollments SELECT id, 1 + id % 7, NULL FROM students WHERE id % 7 < 3",
			nil,
		},
		{
			"SELECT name FROM students "
				.. "WHERE id IN (SELECT student_id FROM enrollments WHERE course_id = ?)",
			{ "2" },
		},
		{
			"SELECT c.title FROM enrollments e JOIN courses c ON c.id = e.course_id "
				.. "WHERE e.student_id = ?",
			{ "8" },
		},
		{
			"SELECT c.title, count(e.student_id) AS students FROM courses c "
				.. "LEFT JOIN enrollments e ON e.course_id = c.id GROUP BY c.id",
			nil,
		},
		{
			"INSERT OR IGNORE INTO enrollments (student_id, course_id) VALUES (?, ?)",
			{ "8", "2" },
		},
		{
			"INSERT OR IGNORE INTO enrollments (student_id, course_id) VALUES (?, ?)",
			{ "8", "3" },
		},
		{
			"INSERT OR IGNORE INTO enrollments (student_id, course_id) VALUES (?, ?)",
			{ "8", "9" },
		},
		{
			"INSERT INTO enrollments VALUES (?, ?, ?) "
				.. "ON CONFLICT (student_id, course_id) DO UPDATE SET grade = excluded.grade",
			{ "8", "3", "5" },
		},
		{ "DELETE FROM students WHERE id = ?", { "8" } },
		{
			"DELETE FROM students "
				.. "WHERE id IN (SELECT student_id FROM enrollments WHERE course_id = ?)",
			{ "1" },
		},
		{ "SELECT * FROM enrollments ORDER BY student_id", nil },
		{ "BEGIN", nil },
		{ "BEGIN IMMEDIATE TRANSACTION", nil },
		{ "COMMIT", nil },
		{ "END", nil },
		{ "ROLLBACK", nil },
		{ "SAVEPOINT a", nil },
		{ "RELEASE SAVEPOINT a", nil },
		{ "ROLLBACK TO a", nil },
		{ "BEGIN; SELECT 1", nil },
		{ "INSERT INTO small (name) VALUES ('ExamplePlayer6'); SELECT 1", nil },
		{ "SELECT 'a;b', ?;", { "c;d" } },
		{ "SELECT name AS \"x;y\" FROM small WHERE name = 'ExamplePlayer' -- ;", nil },
	},
}
