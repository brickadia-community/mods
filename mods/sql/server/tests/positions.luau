--!nonstrict
-- Checks of where errors are in the SQL: what db:try and db:run give, and the Error Position
-- of the logic gates, with stand-ins for components. check(name, ok, detail) counts each
-- check.

local Database = require("../api")
local Gates = require("../gates")

-- Each statement fails at the ^, which isn't part of it, with a message that has this text.
local PLACED = {
	-- syntax
	{ "^SELEC 1", 'near "SELEC": syntax error' },
	{ "SELECT 1 FORM ^t", 'near "t": syntax error' },
	{ "SELECT a FROM t WHERE ^ORDER BY a", 'near "ORDER": syntax error' },
	{ "SELECT a FROM t ORDER BY a NULLS ^a", 'near "a": syntax error' },
	{ "INSERT OR ^select INTO t (a) VALUES (1)", 'near "select": syntax error' },
	{ "UPDATE OR ^5 t SET a = 1", 'near "5": syntax error' },
	{ "SELECT a\n\tFROM t\n\tWHERE a = ^= 1", 'near "=": syntax error' },
	{ "ALTER TABLE t ADD COLUMN x TEXT^, ADD COLUMN y TEXT", 'near ",": syntax error' },
	{ "CREATE TABLE n (a INTEGER, b TEXT ^ADD, c TEXT)", 'near "ADD": syntax error' },
	{ "INSERT INTO t (a) SELECT a FROM t ON CONFLICT (id) ^DO NOTHING", 'near "DO"' },
	{ "SELECT 'é日😀', ^, 1", 'near ",": syntax error' },
	-- the end of the text
	{ "SELECT a FROM t WHERE^", "incomplete input" },
	{ "SELECT (1 + 2 ^", "incomplete input" },
	{ "INSERT OR^", "incomplete input" },
	-- tokens
	{ "SELECT ^'open", "unfinished string" },
	{ 'SELECT 1 AS ^"open', "unfinished name" },
	{ "SELECT 1 ^/* open", "unfinished comment" },
	{ "SELECT ^12ab", 'unrecognized token: "12ab"' },
	{ "SELECT 1 ^# 2", 'unrecognized token: "#"' },
	{ "SELECT ^?0", "variable number must be between" },
	{ "SELECT ^x'41'", "blob literals" },
	{ "SELECT ^0x11112222333344445", "hex literal too big" },
	-- names
	{ "SELECT a, ^nope FROM t", "no such column: nope" },
	{ "SELECT a FROM t WHERE a = 1 AND ^t.nope = 2", "no such column: t.nope" },
	{ "SELECT ^a FROM t JOIN t AS u ON t.id = u.id", "ambiguous column name: a" },
	{ "SELECT (SELECT ^nope FROM t)", "no such column: nope" },
	{ "SELECT a FROM t ORDER BY ^nope", "no such column: nope" },
	{ "UPDATE t SET a = 1, ^nope = 2", "no such column: nope" },
	{ "UPDATE t SET a = ^nope", "no such column: nope" },
	{ "INSERT INTO t (a, ^nope) VALUES (1, 2)", "has no column named nope" },
	{ "SELECT a FROM t, ^nope", "no such table: nope" },
	{ "SELECT ^nope.* FROM t", "no such table: nope" },
	{ "INSERT INTO ^nope VALUES (1)", "no such table: nope" },
	{ "UPDATE ^nope SET a = 1", "no such table: nope" },
	{ "DELETE FROM ^nope", "no such table: nope" },
	{ "DROP TABLE ^nope", "no such table: nope" },
	{ "DROP INDEX ^nope", "no such index: nope" },
	{ "ALTER TABLE ^nope ADD COLUMN x TEXT", "no such table: nope" },
	{ "ALTER TABLE t DROP COLUMN ^nope", "no such column" },
	{ "ALTER TABLE t RENAME COLUMN a TO ^b", "duplicate column name: b" },
	{ "ALTER TABLE t ADD COLUMN ^a TEXT", "duplicate column name: a" },
	{ "CREATE TABLE ^t (a INTEGER)", "table t already exists" },
	{ "CREATE TABLE n (a INTEGER, b TEXT, ^A TEXT)", "duplicate column name: A" },
	{ "CREATE TABLE n (a INTEGER, UNIQUE (a), UNIQUE (a, ^nope))", "no such column: nope" },
	{ "CREATE INDEX i ON t (a, ^nope)", "no such column: nope" },
	{ "WITH c AS (SELECT ^nope FROM t) SELECT * FROM c", "no such column: nope" },
	-- types, functions, and aggregates
	{ "CREATE TABLE n (a INTEGER, b ^BLOB)", "unknown datatype for column" },
	{ "SELECT a, ^nope(a) FROM t", "no such function: nope" },
	{ "SELECT 1 + ^abs(1, 2)", "wrong number of arguments to function abs()" },
	{ "SELECT ^sum(a, b) FROM t", "wrong number of arguments to function sum()" },
	{ "SELECT a FROM t WHERE ^sum(a) > 1", "misuse of aggregate" },
	{ "SELECT ^count(*) AS n FROM t WHERE n > 1", "misuse of aggregate: count()" },
	{ "SELECT sum(a) AS s FROM t HAVING sum(^s) > 1", "misuse of aliased aggregate s" },
	{ "SELECT a FROM t ORDER BY a, ^3", "2nd ORDER BY term out of range" },
	{ "SELECT ^(SELECT a, b FROM t)", "sub-select returns 2 columns" },
	{ "INSERT INTO t (a, b) VALUES (1, 'x'), (^2)", "1 values for 2 columns" },
	-- CHECK constraints
	{ "CREATE TABLE n (a INTEGER CHECK (^nope > 0))", "no such column: nope" },
	{ "CREATE TABLE n (a INTEGER, CHECK (a > ^(SELECT 1)))", "subqueries prohibited in CHECK" },
	{ "CREATE TABLE n (a INTEGER, CHECK (a > ^?))", "parameters prohibited in CHECK" },
	{ "CREATE TABLE n (a INTEGER, CHECK (^count(a) > 0))", "misuse of aggregate function" },
	{ "CREATE TABLE n (a INTEGER, CHECK (^random() > 0))", "non-deterministic use of random()" },
	{ "ALTER TABLE t ADD COLUMN n INTEGER CHECK (^nope > 0)", "no such column: nope" },
	-- what isn't supported
	{ "SELECT * FROM t ^RIGHT JOIN t AS u ON 1", "RIGHT and FULL joins" },
	{ "CREATE TABLE n (a INTEGER REFERENCES t (id) ON DELETE ^CASCADE)", "ON DELETE CASCADE" },
	{ "CREATE TABLE n (a INTEGER REFERENCES t (id) ON UPDATE ^SET NULL)", "ON UPDATE SET NULL" },
	{ "CREATE TABLE n (a INTEGER REFERENCES t ^DEFERRABLE INITIALLY DEFERRED)", "DEFERRABLE" },
	{ "CREATE TABLE n (a INTEGER REFERENCES t (id, ^a))", "foreign key on a" },
	{ "CREATE TABLE n (a INTEGER, FOREIGN KEY (^zz) REFERENCES t (id))", 'unknown column "zz"' },
	{ "CREATE TABLE n (a INTEGER, FOREIGN KEY (a) REFERENCES t (^id, a))", "number of columns" },
	-- a statement that isn't the first, or has text before it
	{ "SELECT 1; SELECT ^nope", "no such column: nope" },
	{ "SELECT ';'; -- ;\nSELECT a FROM t; ^SELEC 1; SELECT 2", 'near "SELEC"' },
	{ " ;; SELECT ^nope;", "no such column: nope" },
	{ "SELECT 1; SELECT 1 +^; SELECT 2", "incomplete input" },
}

-- Statements whose error has no one place in the text.
local UNPLACED = {
	{ "INSERT INTO t (id, a) VALUES (1, 5)", "UNIQUE constraint failed" },
	{ "INSERT INTO t (a, b) VALUES (5, NULL)", "NOT NULL constraint failed" },
	{ "INSERT INTO t (a, b) VALUES ('x', 'y')", "cannot store TEXT value" },
	{ "SELECT 1; INSERT INTO t (id, a) VALUES (1, 5)", "UNIQUE constraint failed" },
	{ "SELECT " .. string.rep("(", 300) .. "1" .. string.rep(")", 300), "nested too deeply" },
	{ "COMMIT", "no transaction is active" },
	{ "", "empty statement" },
}

return function(check: (string, any, any?) -> any)
	local function has(s, part: string): boolean
		return string.find(tostring(s), part, 1, true) ~= nil
	end
	-- a statement of PLACED without its mark, and where the mark was
	local function marked(sql: string): (string, number)
		local at = string.find(sql, "^", 1, true) :: number
		return string.sub(sql, 1, at - 1) .. string.sub(sql, at + 1), at
	end

	local db = Database.memory()
	assert(db:try("CREATE TABLE t (id INTEGER PRIMARY KEY, a INTEGER, b TEXT NOT NULL DEFAULT '')"))
	assert(db:try("INSERT INTO t (a) VALUES (1), (2)"))
	-- twice, as the parse of a statement that fails as it compiles is kept
	for pass = 1, 2 do
		for _, c in PLACED do
			local sql, at = marked(c[1])
			local ok, e, position = db:try(sql)
			check(
				`run {pass}: the place of the error in {c[1]}`,
				not ok and has(e, c[2]) and position == at,
				{ e, position, at }
			)
		end
		for _, c in UNPLACED do
			local ok, e, position = db:try(c[1])
			check(
				`run {pass}: no place for {c[2]}`,
				not ok and has(e, c[2]) and position == nil,
				{ e, position }
			)
		end
	end
	local ok, res, position = db:try("SELECT 1")
	check("a statement that works has no place", ok and res ~= nil and position == nil, position)

	local ranOk, err = pcall(db.run, db, "SELECT nope")
	check(
		"errorPosition gives the place of what db:run raises",
		not ranOk and Database.errorPosition(err) == 8 and err.position == 8,
		err
	)
	check(
		"and nothing for other values",
		Database.errorPosition("text") == nil and Database.errorPosition(nil) == nil
	)
	local execOk, why = pcall(db.exec, db, "SELECT nope")
	check("db:exec still raises text", not execOk and type(why) == "string", why)

	-- the place of an error in a column's default isn't in the statement that uses it
	local hasId, Id = pcall(require, "@lib_id/server/api")
	if hasId then
		assert(db:try("CREATE TABLE d (k TEXT DEFAULT (lower(uuid7())), v INTEGER)"))
		Database.setId(nil)
		local insOk, insErr, insAt = db:try("INSERT INTO d (v) VALUES (1)")
		Database.setId(Id)
		check(
			"an error in a default has no place in the INSERT",
			not insOk and has(insErr, "needs the lib_id mod") and insAt == nil,
			{ insErr, insAt }
		)
	end

	-- Error Position counts characters from 0
	check("the first character is 0", Gates.charsBefore("nope", 1) == 0)
	check("no place stays none", Gates.charsBefore("nope", nil) == nil)
	check("each character counts once", Gates.charsBefore("é日😀x", #"é日😀" + 1) == 3)
	check("the end is the text's length", Gates.charsBefore("é日😀", #"é日😀" + 1) == 3)
end
