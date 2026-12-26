-- The examples on the docs pages, run as written; prints what each returns. An example
-- that needs an optional mod the world doesn't load is skipped, as are the examples on a
-- table such an example makes.
local db = Database.memory()
local out, bad, skipped = {}, 0, 0
local missingTables = {}
local function needsMod(e: string): boolean
	if string.find(e, "needs the [%w_]+ mod") then
		return true
	end
	local name = string.match(e, "no such table: (.+)$")
	return name ~= nil and missingTables[string.lower(name)] == true
end
local function run(sql, params)
	local ok, res = db:try(sql, params)
	if not ok then
		if needsMod(res) then
			skipped += 1
			local made = string.match(sql, "^CREATE TABLE ([%w_]+)")
			if made then
				missingTables[string.lower(made)] = true
			end
		else
			bad += 1
			table.insert(out, "FAIL " .. sql:sub(1, 80) .. " -> " .. res)
		end
	end
	return res
end
for _, sql in
	{
		[[CREATE TABLE scores (id INTEGER PRIMARY KEY, player TEXT NOT NULL UNIQUE, ]]
			.. [[points INTEGER DEFAULT 0, best REAL, joined TEXT DEFAULT ]]
			.. [[('never'), team TEXT, note TEXT, UNIQUE (player, best))]],
		[[CREATE TABLE IF NOT EXISTS teams (name TEXT PRIMARY KEY, color COLOR)]],
		[[CREATE INDEX scores_points ON scores (points)]],
		[[CREATE UNIQUE INDEX IF NOT EXISTS scores_best ON scores (best, player)]],
		[[ALTER TABLE scores ADD COLUMN level INTEGER DEFAULT 1]],
		[[DROP INDEX IF EXISTS scores_best]],
		[[INSERT INTO scores (player, points) VALUES ('ExampleOne', 3), ('ExampleTwo', 5)]],
		[[INSERT OR IGNORE INTO scores (player) VALUES ('ExampleOne')]],
		[[INSERT OR REPLACE INTO scores (id, player) VALUES (1, 'ExamplePlayer')]],
		[[REPLACE INTO scores (id, player) VALUES (1, 'ExamplePlayer')]],
		[[INSERT INTO scores (player, points) VALUES ('ExamplePlayer', 1) ON CONFLICT (player) ]]
			.. [[DO UPDATE SET points = points + excluded.points WHERE excluded.points > 0]],
		[[INSERT INTO scores (player) VALUES ('ExamplePlayer') ON CONFLICT DO NOTHING]],
		[[DELETE FROM scores WHERE points = 0]],
		[[SELECT player, points AS p FROM scores WHERE points BETWEEN ]]
			.. [[5 AND 10 ORDER BY p DESC, player LIMIT 5 OFFSET 10]],
		[[SELECT DISTINCT team FROM scores]],
		[[SELECT team, count(*), sum(points), avg(best), min(points), max(points) ]]
			.. [[FROM scores GROUP BY team HAVING count(*) > 1 ORDER BY 2 DESC]],
		[[SELECT s.player, t.color FROM scores s JOIN teams t ON t.name = s.team]],
		[[SELECT s.player, t.color FROM scores s LEFT JOIN ]]
			.. [[teams t ON t.name = s.team WHERE t.name IS NULL]],
		[[SELECT * FROM scores, teams]],
		[[SELECT * FROM scores CROSS JOIN teams]],
		[[SELECT rowid, * FROM scores ORDER BY best NULLS LAST]],
		[[SELECT oid, _rowid_ FROM scores]],
		[[SELECT CASE WHEN 1 THEN 'a' ELSE 'b' END, CAST('12' AS INTEGER), 'x' COLLATE BINARY, ]]
			.. [[~5, 1 << 3, 6 & 3, 6 | 1, 7 % 3, 'a' || 'b', 5 ISNULL, 5 NOTNULL, 5 IS NOT NULL]],
		[[SELECT 'abc' GLOB 'a[a-c]?', 'ABC' LIKE 'a%', 'a_c' LIKE 'a\_c' ESCAPE '\']],
		[[SELECT abs(-1), round(2.567, 2), min(1, 2), max(1, 2), lower('A'), upper('a'), ]]
			.. [[length('héllo'), substr('hello', 2, 3), substring('hello', 2), trim('xxhixx', ]]
			.. [['x'), ltrim('  a'), rtrim('a  '), replace('aaa', 'a', 'b'), instr('hello', 'l')]],
		[[SELECT coalesce(NULL, 1), ifnull(NULL, 2), nullif(1, 1), iif(1, ]]
			.. [['y', 'n'), typeof(1), typeof(1.5), typeof('a'), typeof(NULL)]],
		[[SELECT count(DISTINCT team), total(points), group_concat(player), ]]
			.. [[group_concat(player, ';'), string_agg(player, ',') FROM scores]],
		[[SELECT regexp_replace('a@b c@d', '(\w+)@(\w+)', '$2 at $1', ]]
			.. [['g'), regexp_substr('order 2026-12-15', '\d{4}-\d\d-\d\d')]],
		[[UPDATE scores SET player = regexp_replace(player, '\s+', ' ', 'g')]],
		[[SELECT player FROM scores WHERE player REGEXP '^Example\d*']],
		[[INSERT INTO scores (player, points) VALUES ('ExampleFour', 3) RETURNING id]],
		[[INSERT INTO scores (player, points) VALUES ('ExamplePlayer', 1) ON CONFLICT ]]
			.. [[(player) DO UPDATE SET points = points + 1 RETURNING *]],
		[[UPDATE scores SET points = points * 2 WHERE team = 'red' RETURNING player, ]]
			.. [[points AS doubled]],
		[[DELETE FROM scores WHERE points = 0 RETURNING player, rowid]],
		[[SELECT player FROM scores WHERE points > (SELECT avg(points) FROM scores)]],
		[[SELECT player, (SELECT color FROM teams WHERE teams.name = scores.team) AS color ]]
			.. [[FROM scores]],
		[[SELECT name FROM teams t WHERE EXISTS (SELECT 1 FROM scores s WHERE s.team = t.name)]],
		[[SELECT player FROM scores WHERE team NOT IN ]]
			.. [[(SELECT name FROM teams WHERE color IS NULL)]],
		[[SELECT team, best FROM (SELECT team, max(points) AS best FROM scores GROUP BY team) ]]
			.. [[AS b WHERE best > 10]],
		[[SELECT s.player, b.best FROM scores s JOIN (SELECT team, max(points) AS best FROM ]]
			.. [[scores GROUP BY team) b ON b.team = s.team]],
		[[CREATE TABLE parts (id INTEGER PRIMARY KEY, parent INTEGER, name TEXT)]],
		[[INSERT INTO parts (parent, name) VALUES (NULL, 'car'), (1, 'engine'), (2, 'piston'), ]]
			.. [[(1, 'wheel')]],
		[[WITH best AS (SELECT team, max(points) AS top FROM scores GROUP BY team) SELECT ]]
			.. [[s.player, s.team FROM scores s JOIN best b ON b.team = s.team ]]
			.. [[AND s.points = b.top]],
		[[WITH red AS (SELECT * FROM scores WHERE team = 'red'), top(name, p) AS (SELECT ]]
			.. [[player, points FROM red ORDER BY points DESC LIMIT 3) SELECT name FROM top ]]
			.. [[WHERE p > (SELECT avg(points) FROM red)]],
		[[WITH RECURSIVE n(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM n WHERE x < 10) ]]
			.. [[SELECT x, x * x FROM n]],
		[[WITH RECURSIVE n(x) AS (SELECT 1 UNION ALL SELECT x * 2 FROM n LIMIT 20) ]]
			.. [[SELECT max(x) FROM n]],
		[[WITH RECURSIVE tree(id, name, depth) AS (
  SELECT id, name, 0 FROM parts WHERE parent IS NULL
  UNION ALL
  SELECT p.id, p.name, tree.depth + 1 FROM parts p JOIN tree ON p.parent = tree.id
  ORDER BY 3 DESC
)
SELECT substr('          ', 1, depth * 2) || name FROM tree]],
		[[WITH best AS (SELECT max(points) AS top FROM scores) UPDATE scores SET note = ]]
			.. [['best' WHERE points = (SELECT top FROM best)]],
		[[UPDATE OR IGNORE scores SET player = trim(player)]],
		[[INSERT INTO teams (name) SELECT DISTINCT team FROM scores WHERE team IS NOT NULL]],
		[[INSERT INTO scores (player, points) SELECT player || '2', points FROM scores WHERE true]]
			.. [[ ORDER BY id ON CONFLICT (player) DO NOTHING]],
		[[CREATE TABLE best AS SELECT team, max(points) AS top FROM scores GROUP BY team]],
		[[UPDATE scores SET team = teams.name FROM teams WHERE lower(teams.name) = ]]
			.. [[lower(scores.team)]],
		[[UPDATE scores SET points = points + b.extra FROM (SELECT team, count(*) AS extra FROM ]]
			.. [[scores GROUP BY team) AS b WHERE b.team = scores.team RETURNING player, points]],
		[[CREATE TABLE events (id INTEGER PRIMARY KEY AUTOINCREMENT, what TEXT)]],
		[[CREATE TABLE visits (id INTEGER, who TEXT, PRIMARY KEY (id AUTOINCREMENT))]],
		[[INSERT INTO events (what) VALUES ('joined') RETURNING id]],
		[[ALTER TABLE best RENAME TO team_best]],
		[[ALTER TABLE team_best RENAME COLUMN top TO most]],
		[[ALTER TABLE team_best DROP COLUMN most]],
		[[SELECT ceil(2.5), floor(-2.5), trunc(-2.5), log(2, 8), pow(2, 10), mod(7, 3), ]]
			.. [[degrees(pi())]],
	}
do
	run(sql)
end
run(
	"UPDATE scores SET points = points + 1, best = max(best, ?) WHERE player = ?",
	{ 2.5, "ExamplePlayer" }
)
run("UPDATE scores SET points = points + :n WHERE player = :p", {
	n = 1i,
	p = "ExamplePlayer",
})
local scores = db:table("scores")
local id = scores:set(nil, {
	player = "ExampleNew",
	points = 3i,
})
scores:set(id, {
	points = 4i,
})
table.insert(
	out,
	"handle: id "
		.. tostring(id)
		.. " points "
		.. tostring(scores:get(id).points)
		.. " count "
		.. tostring(scores:count("points > 2"))
		.. " delete "
		.. tostring(scores:delete(id))
)
local t = Database.quoteName('my "table"')
table.insert(out, "quoteName: " .. t)
run("CREATE TABLE " .. t .. " (id INTEGER PRIMARY KEY, note TEXT)")
run("INSERT INTO " .. t .. " (note) VALUES (?)", { "ExamplePlayer's note" })
local res = db:exec("INSERT INTO scores (player, points) VALUES (?, ?)", { "ExampleX", 10 })
local ret = db:exec("INSERT INTO scores (player) VALUES (?) RETURNING id", { "ExampleFive" })
table.insert(out, "returning: " .. tostring(ret.rows[1].id))
table.insert(out, "exec: " .. res.changes .. " " .. tostring(res.lastInsertId))
local tree = db:exec(
	"WITH RECURSIVE tree(id, name, depth) AS (SELECT id, name, 0 FROM parts WHERE parent IS NULL "
		.. "UNION ALL SELECT p.id, p.name, tree.depth + 1 FROM parts p "
		.. "JOIN tree ON p.parent = tree.id "
		.. "ORDER BY 3 DESC) SELECT substr('          ', 1, depth * 2) || name AS line FROM tree"
)
local lines = {}
for i, r in tree.rows do
	lines[i] = r.line
end
table.insert(out, "tree: " .. table.concat(lines, "|"))
run("UPDATE scores SET points = 20 WHERE player = 'ExampleOne'")
run("UPDATE scores SET points = 1 WHERE player = 'ExampleTwo'")
db:transaction(function(db)
	db:exec("UPDATE scores SET points = points - ? WHERE player = ?", { 5, "ExampleOne" })
	db:exec("UPDATE scores SET points = points + ? WHERE player = ?", { 5, "ExampleTwo" })
end)
run("UPDATE scores SET team = 'red' WHERE player LIKE 'Example%'")
local ok, err = pcall(db.transaction, db, function(db)
	local gone = db:exec("DELETE FROM scores WHERE team = ?", { "red" }).changes
	if gone > 1 then
		error("that's most of the team") -- nothing was deleted
	end
	return gone
end)
table.insert(
	out,
	"transaction: "
		.. tostring(db:exec("SELECT points FROM scores WHERE player = 'ExampleTwo'").values[1][1])
		.. " "
		.. tostring(ok)
		.. " "
		.. tostring(err)
		.. " "
		.. tostring(db:exec("SELECT count(*) FROM scores WHERE team = 'red'").values[1][1])
)
-- the transaction statements and several statements in one call
db:exec("BEGIN")
db:exec("UPDATE scores SET points = points - ? WHERE player = ?", { 5, "ExampleOne" })
db:exec("SAVEPOINT bonus")
db:exec("UPDATE scores SET points = points + 50 WHERE player = ?", { "ExampleTwo" })
db:exec("ROLLBACK TO bonus") -- undoes the bonus only
db:exec("COMMIT")
local several = db:exec([[
    BEGIN;
    UPDATE scores SET points = points - 5 WHERE player = 'ExampleOne';
    UPDATE scores SET points = points + 5 WHERE player = 'ExampleTwo';
    COMMIT;
    SELECT player, points FROM scores ORDER BY points DESC
]])
table.insert(
	out,
	"statements: "
		.. #several.results
		.. " "
		.. tostring(several.rows[1].player)
		.. " "
		.. tostring(several.rows[1].points)
)
if #several.results ~= 5 then
	bad += 1
	table.insert(out, "FAIL several statements gave " .. #several.results .. " results")
end
-- examples with their results given on the page: each SQL, then its first row's values
local players = {
	[[CREATE TABLE players (id INTEGER PRIMARY KEY, name TEXT, stats TEXT)]],
	[[INSERT INTO players (name, stats) VALUES ('ExamplePlayer', '{"score": 12, "tags": ]]
		.. [[["red", "fast"], "pos": {"x": 1.5}}')]],
	[[INSERT INTO players (name, stats) VALUES ('ExamplePlayer2', '{"score": 30, "tags": []}')]],
	[[UPDATE players SET stats = json_set(stats, '$.score', 31, '$.tags[#]', 'mvp') WHERE id = 2]],
	[[CREATE TABLE logins (id TEXT PRIMARY KEY DEFAULT (uuid7()), at TEXT DEFAULT ]]
		.. [[CURRENT_TIMESTAMP, what TEXT) STRICT]],
	[[INSERT INTO logins (what) VALUES ('joined'), ('left')]],
	[[CREATE TABLE logs (id INTEGER PRIMARY KEY, body TEXT)]],
	[[INSERT INTO logs (body) VALUES ('a long line, a long line, a long line')]],
	[[UPDATE logs SET body = compress(body) WHERE id = 1]],
}
for _, sql in players do
	run(sql)
end
for _, c in
	{
		{
			[[SELECT json_remove('{"a":1,"b":[1,2]}', '$.b[0]'), ]]
				.. [[json_patch('{"a":1,"b":2}', '{"b":null,"c":3}')]],
			{ '{"a":1,"b":[2]}', '{"a":1,"c":3}' },
		},
		{
			[[SELECT json_group_object(name, stats ->> 'score') FROM players]],
			{ '{"ExamplePlayer":12,"ExamplePlayer2":31}' },
		},
		{ [[SELECT stats -> 'tags' FROM players WHERE id = 2]], { '["mvp"]' } },
		{ [[SELECT date('2027-01-15', '+1 month', 'start of month')]], { "2027-02-01" } },
		{ [[SELECT datetime(1800000000, 'unixepoch')]], { "2027-01-15 08:00:00" } },
		{ [[SELECT strftime('%Y week %W, day %j', '2027-01-15')]], { "2027 week 02, day 015" } },
		{ [[SELECT timediff('2027-03-01', '2027-01-15')]], { "+0000-01-14 00:00:00.000" } },
		{ [[SELECT date('2023-02-31')]], { "2023-03-03" } },
		{
			[[SELECT count(*), count(DISTINCT id), count(DISTINCT at) FROM logins]],
			{
				2i,
				2i,
				1i,
			},
		},
		{
			[[SELECT count(*) FROM logins WHERE at > datetime('now', '-1 hour')]],
			{
				2i,
			},
		},
		{
			[[SELECT uncompress(body) FROM logs WHERE id = 1]],
			{ "a long line, a long line, a long line" },
		},
	}
do
	local res = run(c[1])
	local row = type(res) == "table" and res.data and res.data[1]
	local same = row ~= nil
	for i, want in c[2] do
		if not row or row[i] ~= want then
			same = false
		end
	end
	if not same and type(res) == "string" and needsMod(res) then
		skipped += 1
	elseif not same then
		bad += 1
		table.insert(
			out,
			"WRONG "
				.. c[1]:sub(1, 80)
				.. " -> "
				.. (if row then tostring(row[1]) else tostring(res))
		)
	end
end
for _, sql in
	{
		"SELECT * FROM scores RIGHT JOIN teams ON 1",
		"SELECT 'a' COLLATE NOCASE",
		"UPDATE scores SET points = count(*) FROM teams",
		"CREATE TABLE z (a INTEGER REFERENCES scores (id) DEFERRABLE INITIALLY DEFERRED)",
		"CREATE TABLE z (a INT PRIMARY KEY AUTOINCREMENT)",
		"CREATE VIEW v AS SELECT 1",
		"PRAGMA table_info(scores)",
		"SELECT (SELECT sum(points)) FROM scores",
	}
do
	local ok, e = db:try(sql)
	if ok then
		bad += 1
	end
	table.insert(out, (if ok then "UNEXPECTED OK " else "refused ") .. sql .. " -> " .. tostring(e))
end

-- the examples on foreign keys, with the error of each that fails
local keys = Database.memory()
local BROKEN = "FOREIGN KEY constraint failed\n"
for _, c in
	{
		{ "CREATE TABLE teams (id INTEGER PRIMARY KEY, name TEXT UNIQUE)" },
		{ "CREATE TABLE members (player TEXT PRIMARY KEY, team INTEGER REFERENCES teams (id))" },
		{ "INSERT INTO teams VALUES (1, 'Red'), (2, 'Blue')" },
		{ "INSERT INTO members VALUES ('ExamplePlayer', 1)" },
		{
			"INSERT INTO members VALUES ('ExampleTwo', 9)",
			BROKEN .. "members (team) points at a row that isn't in teams (id)",
		},
		{
			"DELETE FROM teams WHERE id = 1",
			BROKEN .. "members (team) still points at teams (id)",
		},
		{ "DELETE FROM teams WHERE id = 2" },
		{ "SELECT * FROM members WHERE team IS NOT NULL AND team NOT IN (SELECT id FROM teams)" },
		{ "CREATE TABLE rounds (map TEXT, round INTEGER, PRIMARY KEY (map, round))" },
		{
			"CREATE TABLE wins (map TEXT, round INTEGER, "
				.. "FOREIGN KEY (map, round) REFERENCES rounds (map, round))",
		},
		{ "CREATE TABLE staff (id INTEGER PRIMARY KEY, boss INTEGER REFERENCES staff (id))" },
		{
			"CREATE TABLE houses (id INTEGER PRIMARY KEY, "
				.. "owner TEXT REFERENCES members (player) ON DELETE CASCADE ON UPDATE CASCADE, "
				.. "guest TEXT REFERENCES members (player) ON DELETE SET NULL)",
		},
		{ "INSERT INTO members VALUES ('ExampleTwo', 1)" },
		{ "INSERT INTO houses VALUES (1, 'ExamplePlayer', NULL)" },
		{ "INSERT INTO houses VALUES (2, 'ExampleTwo', 'ExamplePlayer')" },
		{ "UPDATE members SET player = 'ExampleThree' WHERE player = 'ExampleTwo'" },
		{ "DELETE FROM members WHERE player = 'ExamplePlayer'" },
	}
do
	local ok, e = keys:try(c[1])
	local got = if ok then nil else e
	if got ~= c[2] then
		bad += 1
		table.insert(out, "FAIL " .. c[1]:sub(1, 80) .. " -> " .. tostring(got))
	end
end
local houses = keys:exec("SELECT * FROM houses").rows
if #houses ~= 1 or houses[1].owner ~= "ExampleThree" or houses[1].guest ~= nil then
	bad += 1
	table.insert(out, "FAIL the houses that are left")
end

-- the examples on CHECK constraints, with the error of each
local checked = Database.memory()
for _, c in
	{
		{
			"CREATE TABLE items (id INTEGER PRIMARY KEY, "
				.. "name TEXT NOT NULL CHECK (length(name) <= 24), "
				.. "price INTEGER CHECK (price >= 0), sale INTEGER, "
				.. "CONSTRAINT sale_below_price CHECK (sale < price))",
		},
		{ "INSERT INTO items (name, price) VALUES ('Sword', 50)" },
		{
			"INSERT INTO items (name, price) VALUES ('Shield', -5)",
			"CHECK constraint failed: price >= 0",
		},
		{ "UPDATE items SET sale = 60", "CHECK constraint failed: sale_below_price" },
		{
			"CREATE TABLE new_items "
				.. "(id INTEGER PRIMARY KEY, name TEXT, price INTEGER CHECK (price >= 0))",
		},
		{ "INSERT INTO new_items SELECT id, name, price FROM items" },
		{ "SELECT * FROM items WHERE NOT (price >= 0)" },
	}
do
	local ok, e = checked:try(c[1])
	local got = if ok then nil else e
	if got ~= c[2] then
		bad += 1
		table.insert(out, "FAIL " .. c[1]:sub(1, 80) .. " -> " .. tostring(got))
	end
end

-- the examples on many-to-many tables, each query with its rows
local links = Database.memory()
for _, c in
	{
		{ "CREATE TABLE students (id INTEGER PRIMARY KEY, name TEXT UNIQUE)" },
		{ "CREATE TABLE courses (id INTEGER PRIMARY KEY, title TEXT)" },
		{
			"CREATE TABLE enrollments ("
				.. "student_id INTEGER NOT NULL REFERENCES students ON DELETE CASCADE, "
				.. "course_id INTEGER NOT NULL REFERENCES courses ON DELETE CASCADE, "
				.. "PRIMARY KEY (student_id, course_id))",
		},
		{
			"INSERT INTO students VALUES "
				.. "(1, 'ExamplePlayer'), (2, 'ExampleTwo'), (3, 'ExampleThree')",
		},
		{ "INSERT INTO courses VALUES (1, 'Masonry'), (2, 'Wiring'), (3, 'Flying')" },
		{ "INSERT INTO enrollments VALUES (1, 1), (1, 2), (2, 1)" },
		{
			"SELECT c.title FROM enrollments e JOIN courses c ON c.id = e.course_id "
				.. "WHERE e.student_id = 1",
			"Masonry;Wiring",
		},
		{
			"SELECT s.name FROM enrollments e JOIN students s ON s.id = e.student_id "
				.. "WHERE e.course_id = 1",
			"ExamplePlayer;ExampleTwo",
		},
		{
			"SELECT c.title FROM students s JOIN enrollments e ON e.student_id = s.id "
				.. "JOIN courses c ON c.id = e.course_id WHERE s.name = 'ExamplePlayer'",
			"Masonry;Wiring",
		},
		{
			"SELECT name FROM students "
				.. "WHERE id IN (SELECT student_id FROM enrollments WHERE course_id = 1)",
			"ExamplePlayer;ExampleTwo",
		},
		{
			"SELECT c.title, count(e.student_id) AS students FROM courses c "
				.. "LEFT JOIN enrollments e ON e.course_id = c.id GROUP BY c.id",
			"Masonry,2;Wiring,1;Flying,0",
		},
		{
			"SELECT s.name, count(e.course_id) AS courses FROM students s "
				.. "LEFT JOIN enrollments e ON e.student_id = s.id GROUP BY s.id",
			"ExamplePlayer,2;ExampleTwo,1;ExampleThree,0",
		},
		{ "SELECT count(*) FROM enrollments WHERE course_id = 1", "2" },
		{ "INSERT OR IGNORE INTO enrollments (student_id, course_id) VALUES (3, 1)", 1 },
		{ "INSERT OR IGNORE INTO enrollments (student_id, course_id) VALUES (3, 1)", 0 },
		{ "ALTER TABLE enrollments ADD COLUMN grade INTEGER" },
		{
			"INSERT INTO enrollments (student_id, course_id, grade) VALUES (1, 2, 5) "
				.. "ON CONFLICT (student_id, course_id) DO UPDATE SET grade = excluded.grade",
			1,
		},
		{ "SELECT grade FROM enrollments WHERE student_id = 1 AND course_id = 2", "5" },
		{ "DELETE FROM enrollments WHERE student_id = 2 AND course_id = 1", 1 },
		{ "DELETE FROM students WHERE id = 1", 1 },
		{ "SELECT student_id, course_id FROM enrollments", "3,1" },
		{ "SELECT count(*) FROM courses", "3" },
	}
do
	local ok, r = links:try(c[1])
	local got = r
	if ok and type(c[2]) == "string" then
		local rows = {}
		for i, row in r.data do
			local cells = {}
			for j, v in row do
				cells[j] = tostring(v)
			end
			rows[i] = table.concat(cells, ",")
		end
		got = table.concat(rows, ";")
	elseif ok then
		got = if c[2] then r.changes else nil
	end
	if got ~= c[2] then
		bad += 1
		table.insert(out, "FAIL " .. c[1]:sub(1, 80) .. " -> " .. tostring(got))
	end
end
-- the example of the SQL Trigger gate: what its Statement gives for each change, and of
-- onChange
local shop = Database.memory()
local T = Database._triggers()
for _, sql in
	{
		"CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT, price INTEGER)",
		"CREATE TABLE price_log (item_id INTEGER, was INTEGER, now INTEGER)",
	}
do
	shop:exec(sql)
end
local function logAfter(statement: string, change: string): string
	local w = T.watcher({
		push = function(item)
			local binds = T.bindings(statement, item.names)
			local ok, e = shop:_each(statement, #item.changes, function(i)
				return T.paramsFor(binds, item.changes[i])
			end, {})
			if not ok then
				bad += 1
				table.insert(out, "FAIL " .. statement .. " -> " .. tostring(e))
			end
		end,
	})
	T.aim(w, shop, "items", { update = true }, { price = "price" })
	shop:exec(change)
	T.stop(w)
	local rows = {}
	for _, row in shop:exec("SELECT * FROM price_log ORDER BY rowid").values do
		table.insert(rows, `{row[1]}, {row[2]}, {row[3]}`)
	end
	shop:exec("DELETE FROM price_log")
	return table.concat(rows, " and ")
end
shop:exec("INSERT INTO items (name, price) VALUES ('Lamp', 10), ('Chair', 25)")
for _, c in
	{
		{
			"INSERT INTO price_log (item_id, was, now) VALUES (:new_id, :old_price, :new_price)",
			"UPDATE items SET price = price + 5",
			"1, 10, 15 and 2, 25, 30",
		},
		{
			"INSERT INTO price_log (item_id, was, now) "
				.. "SELECT :new_id, :old_price, :new_price WHERE :new_price > :old_price",
			"UPDATE items SET price = 20",
			"1, 15, 20",
		},
	}
do
	local got = logAfter(c[1], c[2])
	if got ~= c[3] then
		bad += 1
		table.insert(out, "FAIL " .. c[1] .. " -> " .. got)
	end
end
local heard = {}
local stop = db:table("scores"):onChange(function(event, rows)
	for _, row in rows do
		if event == "insert" then
			table.insert(heard, row.new.player .. " is new")
		elseif event == "update" then
			table.insert(heard, `{row.new.player} {row.old.points} {row.new.points}`)
		else
			table.insert(heard, row.old.player .. " is gone")
		end
	end
end)
local told = db:exec("SELECT player, points FROM scores ORDER BY id").values
db:exec("UPDATE scores SET points = points + 1")
T.fire()
stop()
db:exec("UPDATE scores SET points = points + 1")
T.fire()
for i, row in told do
	told[i] = `{row[1]} {row[2]} {if row[2] == Database.NULL then row[2] else row[2] + 1i}`
end
if #told == 0 or table.concat(heard, ";") ~= table.concat(told, ";") then
	bad += 1
	table.insert(out, "FAIL onChange -> " .. table.concat(heard, ";"))
end
if skipped > 0 then
	table.insert(out, 1, skipped .. " examples skipped: they need an optional mod")
end
return bad .. " failures\n" .. table.concat(out, "\n")
