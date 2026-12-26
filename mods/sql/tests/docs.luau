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
		"SELECT 1 UNION SELECT 2",
		"SELECT * FROM scores RIGHT JOIN teams ON 1",
		"SELECT 'a' COLLATE NOCASE",
		"SELECT points AS p FROM scores WHERE p > 1",
		"UPDATE scores SET points = count(*) FROM teams",
		"INSERT INTO teams (name) SELECT 'a' UNION SELECT 'b'",
		"CREATE TABLE z (a INTEGER REFERENCES scores (id))",
		"CREATE TABLE z (a INT PRIMARY KEY AUTOINCREMENT)",
		"CREATE VIEW v AS SELECT 1",
		"PRAGMA table_info(scores)",
		"WITH x(n) AS (SELECT 1 UNION SELECT n + 1 FROM x WHERE n < 3) SELECT * FROM x",
		"SELECT (SELECT sum(points)) FROM scores",
	}
do
	local ok, e = db:try(sql)
	table.insert(out, (if ok then "UNEXPECTED OK " else "refused ") .. sql .. " -> " .. tostring(e))
end
if skipped > 0 then
	table.insert(out, 1, skipped .. " examples skipped: they need an optional mod")
end
return bad .. " failures\n" .. table.concat(out, "\n")
