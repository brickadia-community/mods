"""Hand-written regression statements for sql, with SQLite's answers, in gen.py's corpus
format: big integers and hex literals, integer overflow, shifts, named parameters of false,
quoted names with doubled quotes, IN lists of constants (the hash set) with affinity,
LIKE ... ESCAPE, text that isn't valid UTF-8, ORDER BY with LIMIT + OFFSET over 2,000,
count(*) without a scan, infinities and NaN, the expression depth and argument limits,
conversions of text and REALs to integers, the rows bare columns read, NOT where an operand
starts, named parameters used twice, and the ORDER BY and GROUP BY terms, tokens, parameter
numbers, and result column aliases of the cases under "terms", columns that give numbers and
text, IS TRUE, and upserts whose subqueries read the new row.

usage: python -I regress.py <out dir>

A statement may give SQLite its own SQL and parameters (for text that isn't valid UTF-8,
which SQLite only gets as a BLOB cast to TEXT); the engine runs the first form.
"""
import os
import random
import sqlite3
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from corpus import tag, write_json, write_luau  # noqa: E402

OUT = sys.argv[1]
rng = random.Random(7)


def json_params(p):
    if p is None:
        return None
    conv = lambda v: v.hex() if isinstance(v, bytes) else v
    if isinstance(p, dict):
        return {k: conv(v) for k, v in p.items()}
    return [conv(v) for v in p]


def run(stmts):
    con = sqlite3.connect(":memory:", isolation_level=None)
    out = []
    for s in stmts:
        sql, params, ordered = s[0], s[1], s[2]
        qsql = s[3] if len(s) > 3 else sql
        qparams = s[4] if len(s) > 4 else params
        before = con.total_changes
        r = {"sql": sql, "params": json_params(params), "ordered": ordered}
        try:
            cur = con.execute(qsql, qparams if qparams is not None else ())
            rows = cur.fetchall()
            r["ok"] = True
            if cur.description and sql.lstrip().upper().startswith(("SELECT", "WITH", "INSERT")):
                r["columns"] = [d[0] for d in cur.description]
                r["rows"] = [[tag(v) for v in row] for row in rows]
            r["changes"] = con.total_changes - before
            r["lastInsertId"] = con.execute("SELECT last_insert_rowid()").fetchone()[0]
        except sqlite3.Error as e:
            r["ok"] = False
            r["error"] = str(e)
        out.append(r)
    return out


def S(sql, params=None, ordered=None, *alt):
    if ordered is None:
        ordered = "ORDER BY" in sql.upper()
    return (sql, params, ordered, *alt)


INT_MIN = "(-9223372036854775807-1)"

numbers = [
    S("SELECT -9223372036854775808, typeof(-9223372036854775808)"),
    S("SELECT - 9223372036854775808, -(9223372036854775808), -09223372036854775808"),
    S("SELECT -(-(9223372036854775808)), typeof(-(-(9223372036854775808))), -9223372036854775809"),
    S("SELECT 1 - -9223372036854775808, typeof(-+9223372036854775808), -9223372036854775808.0"),
    S("SELECT 9223372036854775808, typeof(9223372036854775808), 99999999999999999999 + 0"),
    S("SELECT 0x7FFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF, 0x123456789ABCDEF, typeof(0x123456789ABCDEF)"),
    S("SELECT 0x8000000000000000, 0x00000000000000000001, 0xabcdef0123456, 0x1f + 1"),
    S("SELECT 0x10000000000000000"),
    S("SELECT -0x8000000000000000"),
    S("SELECT -0x7FFFFFFFFFFFFFFF, -0xFFFFFFFFFFFFFFFF"),
    S(f"SELECT -9223372036854775808 * -1, {INT_MIN} * -1, -1 * {INT_MIN}, typeof({INT_MIN} * -1)"),
    S("SELECT 4611686018427387904 * -2, 4611686018427387904 * 2, 9223372036854775807 * 2, -9223372036854775807 * 2"),
    S(f"SELECT {INT_MIN} / -1, {INT_MIN} % -1, {INT_MIN} - 1, 9223372036854775807 + 1"),
    S(f"SELECT 1 >> {INT_MIN}, 1 << {INT_MIN}, -5 >> {INT_MIN}, -5 << {INT_MIN}"),
    S("SELECT -1 >> 70, 1 << 63, -8 >> 1, 5 << -1, -5 >> -64, 3 << 64"),
    S("SELECT '99999999999999999999' + 0, typeof('99999999999999999999' + 0)"),
    S("SELECT CAST('99999999999999999999' AS INTEGER), CAST('-9223372036854775809' AS INTEGER), CAST('-9223372036854775808' AS INTEGER)"),
    S("SELECT '9223372036854775807' + 0, '-9223372036854775808' + 0, typeof('-9223372036854775808' + 0)"),
    S("CREATE TABLE n0 (id INTEGER PRIMARY KEY, v INTEGER, t TEXT) STRICT"),
    S("INSERT INTO n0 (v) VALUES ('-9223372036854775808')"),
    S("INSERT INTO n0 (v) VALUES ('99999999999999999999')"),
    S("INSERT INTO n0 (v) VALUES (0x8000000000000000)"),
    S("SELECT id, v, typeof(v) FROM n0 ORDER BY id"),
    # named parameters of false
    S("SELECT :a IS NULL, :a + 0, @b IS NULL, $c IS NULL, :d IS NULL", {"a": False, "b": False, "c": True, "d": None}),
    S("INSERT INTO n0 (v, t) VALUES (:v, :t)", {"v": False, "t": "x"}),
    S("SELECT v, v IS NULL FROM n0 WHERE t = :t", {"t": "x"}),
    S("SELECT coalesce(:a, 9) + 0, ifnull(:a, 7) + 1", {"a": False}),
    # quoted names with doubled quotes
    S('CREATE TABLE "q""t" ("x""y" INTEGER PRIMARY KEY, "a b" TEXT, `c``d` TEXT) STRICT'),
    S('INSERT INTO "q""t" ("a b", `c``d`) VALUES (\'p\', \'q\')'),
    S('INSERT INTO "q""t" ("x""y", "a b") VALUES (5, \'r\')'),
    S('SELECT "x""y", "a b", `c``d`, [a b] FROM "q""t" ORDER BY 1'),
    S('SELECT * FROM "q""t" ORDER BY "x""y" DESC'),
    S('SELECT "q""t"."x""y" FROM "q""t" WHERE "x""y" = 5'),
    S('UPDATE "q""t" SET "a b" = \'z\' WHERE "x""y" = 5'),
    S('SELECT * FROM "q""t"" WHERE 1=1 --"'),
    S('UPDATE "q""t" SET "a b"" = 0 WHERE 1=1 --" = 1'),
    S('SELECT count(*) FROM "q""t" WHERE "a b" = \'z\''),
]

in_lists = [S("CREATE TABLE v1 (id INTEGER PRIMARY KEY, i INTEGER, r REAL, t TEXT) STRICT")]
for k in range(40):
    i = rng.choice([None, rng.randint(-3, 8)])
    r = rng.choice([None, rng.randint(-6, 12) / 2])
    t = rng.choice([None, "1", "2", "2.5", "a", "A", "3", "", " 1"])
    in_lists.append(S("INSERT INTO v1 (i, r, t) VALUES (?, ?, ?)", [i, r, t]))
in_lists += [
    S("SELECT id FROM v1 WHERE i IN (1, 2.0, '3', NULL, 7)"),
    S("SELECT id FROM v1 WHERE i IN (1, 2.5, '4', 'x')"),
    S("SELECT id FROM v1 WHERE t IN ('1', 1, 'a', 2.5, 3)"),
    S("SELECT id FROM v1 WHERE r IN (1, '2.5', 3, '-1')"),
    S("SELECT id FROM v1 WHERE i NOT IN (1, 2, NULL)"),
    S("SELECT id FROM v1 WHERE i NOT IN (1, 2)"),
    S("SELECT id FROM v1 WHERE t NOT IN ('a', '1')"),
    S("SELECT id FROM v1 WHERE i IN (?, ?, ?)", [1, "2", 3.0]),
    S("SELECT id FROM v1 WHERE t IN (:x, :y)", {"x": "a", "y": 2.5}),
    S("SELECT id, i IN (1, 2), t IN ('a', NULL), r NOT IN (1.5, 2) FROM v1 ORDER BY id"),
    S("SELECT id FROM v1 WHERE i + 0 IN (1, '2', 3)"),
    S("SELECT id FROM v1 WHERE id IN (1, 3, 5, 99)"),
    S("SELECT id FROM v1 WHERE i IN (-1 * 2, 1 + 1, 7 - 4)"),
    S("SELECT id FROM v1 WHERE i IN (i, 1)"),
    S("SELECT 1 IN (1.0), '1' IN (1), 1 IN ('1'), 1 IN (NULL, 1), 2 IN (NULL, 1), NULL IN (1)"),
    S("SELECT 1 IN (), 1 NOT IN (), 9223372036854775807 IN (9223372036854775806, 9.2233720368547758e18)"),
    S("SELECT 9007199254740993 IN (9007199254740992), 9007199254740993 IN (9007199254740993, 1)"),
]

likes = [
    S("SELECT 'aXb' LIKE 'aXXb' ESCAPE 'X', 'a%' LIKE 'aX%' ESCAPE 'X', 'ab' LIKE 'aX%' ESCAPE 'X'"),
    S("SELECT 'ax' LIKE 'ax' ESCAPE 'X', 'A' LIKE 'a' ESCAPE 'A', 'a' LIKE 'Aa' ESCAPE 'A'"),
    S("SELECT 'a\\' LIKE 'a\\' ESCAPE '\\', 'a%b' LIKE 'a%%b' ESCAPE '%', 'axb' LIKE 'a%%b' ESCAPE '%'"),
    S("SELECT 'a_b' LIKE 'a__b' ESCAPE '_', 'aã' LIKE 'aã' ESCAPE 'é', 'a%' LIKE 'aé%' ESCAPE 'é'"),
    S("SELECT 'ABC' LIKE 'aBc', 'abc' LIKE 'A_C', 'É' LIKE 'é', 'b' GLOB '[abc]', 'c' GLOB '[c-a]'"),
    S("SELECT ']' GLOB '[]]', 'b' GLOB '[^]]', '-' GLOB '[a-]', 'x' GLOB '[abc', 'a' GLOB '[]', 'é' GLOB '[à-ê]'"),
    S("SELECT 'a' LIKE 'a' ESCAPE 'ab'"),
    S("SELECT 'a' LIKE 'a' ESCAPE ''"),
]

bad = b"\x80abc"
lead = b"\xe9\x80\x80\x80abc"
utf = [
    S("SELECT length(?) AS n, substr(?, 2, 2) AS s, substr(?, -2) AS e", [bad, bad, bad], False,
      "SELECT length(CAST(? AS TEXT)) AS n, substr(CAST(? AS TEXT), 2, 2) AS s, substr(CAST(? AS TEXT), -2) AS e", [bad, bad, bad]),
    S("SELECT trim(?, ?) AS t, ltrim(?, ?) AS l", [b"\x80ab\x80", b"\x80", b"\x80\x80ab", b"\x80"], False,
      "SELECT trim(CAST(? AS TEXT), CAST(? AS TEXT)) AS t, ltrim(CAST(? AS TEXT), CAST(? AS TEXT)) AS l", [b"\x80ab\x80", b"\x80", b"\x80\x80ab", b"\x80"]),
    S("SELECT length(?) AS n, substr(?, 2) AS s, length(substr(?, 1, 1)) AS f", [lead, lead, b"\xc3"], False,
      "SELECT length(CAST(? AS TEXT)) AS n, substr(CAST(? AS TEXT), 2) AS s, length(substr(CAST(? AS TEXT), 1, 1)) AS f", [lead, lead, b"\xc3"]),
    S("SELECT instr(?, 'b') AS i, length(rtrim(?)) AS r", [bad, b"ab\x80  "], False,
      "SELECT instr(CAST(? AS TEXT), 'b') AS i, length(rtrim(CAST(? AS TEXT))) AS r", [bad, b"ab\x80  "]),
]

big = [S("CREATE TABLE big2 (id INTEGER PRIMARY KEY, v INTEGER, s TEXT) STRICT"), S("CREATE TABLE e2 (id INTEGER PRIMARY KEY, v INTEGER) STRICT")]
for _ in range(6):
    rows = ", ".join(f"({rng.randint(0, 999)}, 'w{rng.randint(0, 99999):05d}')" for _ in range(500))
    big.append(S(f"INSERT INTO big2 (v, s) VALUES {rows}"))
big += [
    S("SELECT id, v FROM big2 ORDER BY v, id LIMIT 5 OFFSET 2500"),
    S("SELECT id FROM big2 ORDER BY v DESC, id LIMIT 2100"),
    S("SELECT s FROM big2 ORDER BY s, id LIMIT 3 OFFSET 2000"),
    S("SELECT id FROM big2 ORDER BY v, id LIMIT 10 OFFSET 2995"),
    S("SELECT count(*) FROM big2"),
    S("SELECT count(*), max(v) FROM big2"),
    S("SELECT count(*) + 1, count(*) * 2 FROM big2 HAVING count(*) > 10"),
    S("SELECT count(*) FROM big2 HAVING count(*) > 5000"),
    S("SELECT count(*) FROM big2 WHERE v > 500"),
    S("DELETE FROM big2 WHERE id % 3 = 0"),
    S("SELECT count(*) FROM big2"),
    S("SELECT count(*), count(*) FROM big2 AS b"),
    S("SELECT count(*) FROM e2"),
    S("SELECT count(*), 5 FROM e2"),
    S("SELECT count(*) FROM e2 HAVING count(*) > 0"),
]

# infinities, and NaN (which SQLite stores and returns as NULL); expression depth and the
# argument count at SQLite's limits
limits = [
    S("SELECT 1e999 - 1e999, typeof(1e999 - 1e999), 0.0 * 1e999, 1e999 / 1e999, -1e999 + 1e999 IS NULL"),
    S("SELECT 1e999, -1e999, typeof(1e999), 1e999 > 1e308, abs(-1e999), CAST(1e999 AS INTEGER), CAST(-1e999 AS INTEGER)"),
    S("SELECT 1e308 * 10 - 1e308 * 10, (1e999 - 1e999) IS NULL, coalesce(1e999 - 1e999, 7), ifnull(1e999 * 0, 'n')"),
    S("CREATE TABLE f (id INTEGER PRIMARY KEY, r REAL) STRICT"),
    S("INSERT INTO f (r) VALUES (1e999), (-1e999), (1.0), (NULL)"),
    S("SELECT sum(r), total(r), avg(r), max(r), min(r), count(r) FROM f"),
    S("SELECT sum(r), total(r), avg(r) FROM f WHERE r > 0"),
    S("SELECT sum(r), total(r), avg(r) FROM f WHERE r < 2"),
    S("SELECT r FROM f ORDER BY r"),
    S("SELECT r FROM f ORDER BY r DESC"),
    S("INSERT INTO f (r) VALUES (1e999 - 1e999)"),
    S("SELECT id, r, typeof(r) FROM f ORDER BY id"),
    S("SELECT id FROM f WHERE r = 1e999 OR r = -1e999 ORDER BY id"),
    S("SELECT 0" + " + 1" * 999),
    S("SELECT 0" + " + 1" * 1000),
    S("SELECT max(" + ", ".join(["1"] * 127) + ")"),
    S("SELECT max(" + ", ".join(["1"] * 128) + ")"),
]

# CAST AS INTEGER and the integer arguments of functions read the integer at the start of text;
# -0.0 prints as 0.0; abs() reads text as REAL; min() keeps the last of equal values; LIMIT and
# OFFSET take text only when all of it is a number; result aliases in HAVING and ORDER BY
# expressions; whole REALs past 2^53 group with the INTEGERs they equal
conversions = [
    S("SELECT CAST('1e2' AS INTEGER), CAST('12.9e1' AS INTEGER), CAST('  +5x' AS INTEGER), CAST('99999999999999999999' AS INTEGER), CAST('-99999999999999999999' AS INTEGER), CAST('.5' AS INTEGER), CAST('-' AS INTEGER), CAST(' 1e2 ' AS INTEGER), CAST('-0012' AS INTEGER)"),
    S("SELECT '1e2' | 0, '12.9' | 0, '1e2' << 1, ~'1e2', substr('hello', '2e0'), substr('hello', 1, '2.9'), round(1.2345, '2e0')"),
    S("SELECT -0.0 || '', (0.0 * -1) || '', CAST(0.0 * -1 AS TEXT), length(-0.0), json_quote(-0.0), json_array(-0.0)"),
    S("SELECT abs('-3'), abs(''), abs(' -4 '), typeof(abs('2')), abs('x'), typeof(abs(-2))"),
    S("SELECT typeof(min(1, 1.0)), typeof(max(1.0, 1)), typeof(max(1, 1.0)), typeof(min(1.0, 1)), typeof(min(2, 1, 1.0))"),
    S("CREATE TABLE c3 (id INTEGER PRIMARY KEY, a INTEGER, i INTEGER, f REAL) STRICT"),
    S("INSERT INTO c3 (a, i, f) VALUES (1, 9007199254740992, NULL), (2, NULL, 9007199254740992.0), (2, 4611686018427387904, NULL), (3, NULL, 4611686018427387904.0), (2, NULL, -9223372036854775808.0), (1, -9223372036854775808, NULL)"),
    S("SELECT id FROM c3 ORDER BY id LIMIT 'a'"),
    S("SELECT id FROM c3 ORDER BY id LIMIT ' 2 '"),
    S("SELECT id FROM c3 ORDER BY id LIMIT '1e1' OFFSET '4'"),
    S("SELECT id FROM c3 ORDER BY id LIMIT '2.5'"),
    S("SELECT id FROM c3 ORDER BY id LIMIT 1e300"),
    S("SELECT id FROM c3 ORDER BY id LIMIT 2 OFFSET 'x'"),
    S("SELECT a AS p, count(*) AS c FROM c3 GROUP BY p HAVING c > 1 AND p > 0 ORDER BY -p"),
    S("SELECT a AS p FROM c3 ORDER BY -p, id"),
    S("SELECT a, max(id) AS m FROM c3 GROUP BY a HAVING m > 2 ORDER BY m * -1"),
    S("SELECT count(*) AS n FROM c3 HAVING n > 2"),
    S("SELECT a AS p, count(*) AS n FROM c3 GROUP BY p > 1 ORDER BY n"),
    S("SELECT count(DISTINCT coalesce(i, f)) FROM c3"),
    S("SELECT DISTINCT typeof(coalesce(i, f)) = typeof(coalesce(i, f)) FROM c3"),
    S("SELECT count(*) FROM c3 GROUP BY coalesce(i, f) ORDER BY 1"),
]

# Bare columns of a grouped SELECT read the group's first row; next to min() or max(), the row
# where the last of them (result columns, then ORDER BY, then HAVING) took a new value, with
# NULLs taken while it has none and a DISTINCT repeat keeping the row before's choice
bare = [
    S("CREATE TABLE bc (id INTEGER PRIMARY KEY, g INTEGER, a TEXT, n INTEGER, m INTEGER) STRICT"),
    S("INSERT INTO bc (g, a, n, m) VALUES (1, 'a', 5, 1), (2, 'p', NULL, NULL), (1, 'b', 3, 9), (2, 'q', NULL, 4), (1, 'c', 3, 2), (2, 'r', 4, NULL), (1, 'd', 7, 0), (2, 's', NULL, 8), (1, 'e', NULL, 5), (2, 't', 2, 4), (1, 'f', 7, NULL), (3, 'u', NULL, NULL), (3, 'v', NULL, NULL)"),
    S("CREATE TABLE bj (id INTEGER PRIMARY KEY, g INTEGER, w TEXT) STRICT"),
    S("INSERT INTO bj (g, w) VALUES (2, 'x'), (1, 'y'), (2, 'z'), (1, 'w'), (4, 'k')"),
    S("SELECT g, a, count(*) FROM bc GROUP BY g"),
    S("SELECT g, a, sum(n), avg(m), total(n), group_concat(a) FROM bc GROUP BY g"),
    S("SELECT a, count(*) FROM bc"),
    S("SELECT a, sum(n) FROM bc"),
    S("SELECT a, count(*) FROM bc WHERE g = 2"),
    S("SELECT g, a FROM bc GROUP BY g"),
    S("SELECT g, a, count(*) FROM bc GROUP BY g HAVING a > 'b'"),
    S("SELECT g, a, count(*) FROM bc GROUP BY g ORDER BY a DESC"),
    S("SELECT a, count(DISTINCT n) FROM bc GROUP BY g"),
    S("SELECT g, a, max(n) FROM bc GROUP BY g"),
    S("SELECT g, a, min(n) FROM bc GROUP BY g"),
    S("SELECT a, max(n) FROM bc"),
    S("SELECT a, min(m) FROM bc"),
    S("SELECT g, a, count(*), max(n) FROM bc GROUP BY g"),
    S("SELECT g, a, max(n), count(*) FROM bc GROUP BY g"),
    S("SELECT g, a, max(n), sum(m) FROM bc GROUP BY g"),
    S("SELECT g, a, max(n), max(m) FROM bc GROUP BY g"),
    S("SELECT g, a, max(m), max(n) FROM bc GROUP BY g"),
    S("SELECT g, a, min(n), max(m) FROM bc GROUP BY g"),
    S("SELECT g, max(n), a, min(n) FROM bc GROUP BY g"),
    S("SELECT g, a, max(m), max(n), max(m) FROM bc GROUP BY g"),
    S("SELECT g, a, max(n) + max(n) FROM bc GROUP BY g"),
    S("SELECT g, a, max(n), max(n + 0) FROM bc GROUP BY g"),
    S("SELECT g, a FROM bc GROUP BY g HAVING max(m) >= 0 ORDER BY max(n)"),
    S("SELECT g, a FROM bc GROUP BY g HAVING max(n) >= 0 ORDER BY max(m)"),
    S("SELECT g, a, max(n) FROM bc GROUP BY g HAVING max(m) >= 0"),
    S("SELECT g, a, max(m) FROM bc GROUP BY g HAVING max(n) >= 0"),
    S("SELECT g, a, max(n) FROM bc GROUP BY g ORDER BY min(m)"),
    S("SELECT g, a, max(DISTINCT n) FROM bc GROUP BY g"),
    S("SELECT g, a, min(DISTINCT m) FROM bc GROUP BY g"),
    S("SELECT g, a, max(n), max(DISTINCT n) FROM bc GROUP BY g"),
    S("SELECT g, a, max(DISTINCT n), max(n) FROM bc GROUP BY g"),
    S("SELECT g, a, max(DISTINCT m), min(DISTINCT n) FROM bc GROUP BY g"),
    S("SELECT g, a, max(a) FROM bc GROUP BY g"),
    S("SELECT g, a, max(n) FROM bc WHERE n IS NULL GROUP BY g"),
    S("SELECT bj.g, a, w, count(*) FROM bj JOIN bc ON bc.g = bj.g GROUP BY bj.g"),
    S("SELECT bj.g, a, w, max(n) FROM bj JOIN bc ON bc.g = bj.g GROUP BY bj.g"),
    S("SELECT bj.g, a, w, count(*) FROM bj LEFT JOIN bc ON bc.g = bj.g GROUP BY bj.g"),
    S("SELECT g, (SELECT a FROM bc AS i WHERE i.g = o.g AND i.n IS NOT NULL), max(m) FROM bc AS o GROUP BY g"),
    S("SELECT g, a, count(*) FROM (SELECT * FROM bc ORDER BY id DESC) GROUP BY g"),
    S("SELECT g, a, count(*) FROM bc WHERE id > 3 GROUP BY g"),
    S("SELECT g, a, max(m) FROM bc WHERE n IN (3, 7) GROUP BY g"),
]

# NOT where an operand starts, which takes what follows up to the next AND or OR, and a named
# parameter used twice, which keeps its number
operands = [
    S("SELECT 1 + NOT 0, 1 + NOT 0 = 0, 2 * NOT 0 + 1, - NOT 1, 1 = NOT 0, NOT 0 + 1"),
    S("SELECT 1 + NOT 0 AND 0, 5 < NOT 0, 1 || NOT 0, 1 + NOT NULL, 1 + NOT 0 OR 1, 1 + NOT 2 + 3"),
    S("SELECT 3 BETWEEN NOT 1 AND 5, 1 IN (NOT 0), CASE NOT 0 WHEN 1 THEN 'y' END, abs(NOT 0)"),
    S("SELECT 1 + NOT 0 IS 1, 1 + NOT 0 BETWEEN 0 AND 0, 1 + NOT 0 LIKE 1, 2 = NOT NOT 3, 1 + ~ NOT 0"),
    S("SELECT 1 + NOT 0 IN (0), 1 + NOT 0 ISNULL, 1 + NOT 0 NOT NULL, 1 + NOT 0 < 1 = 0, 2 * NOT 0 * 3"),
    S("SELECT 1 < 2 = NOT 0 < 1, 1 + NOT -1, 1 + NOT EXISTS (SELECT 1), 1 + NOT 0 COLLATE BINARY"),
    S("CREATE TABLE o9 (id INTEGER PRIMARY KEY, a INTEGER, b INTEGER) STRICT"),
    S("INSERT INTO o9 (a, b) VALUES (0, 1), (1, 0), (1, 1), (0, 0), (NULL, 1)"),
    S("SELECT id FROM o9 WHERE a = NOT b ORDER BY id"),
    S("SELECT id, a + NOT b, a * NOT b = 0 FROM o9 ORDER BY id"),
    S("SELECT :a, :a, ?", [1, 2]),
    S("SELECT :a, ?, :a", [1, 2]),
    S("SELECT ?1, :a, ?", [1, 2, 3]),
    S("SELECT ?3, ?", [1, 2, 3, 4]),
    S("SELECT :a, :b, :a, ?, :b", [1, 2, 3]),
]

# TRUE and FALSE as constants in ORDER BY and GROUP BY, an alias inside parentheses or
# COLLATE in ORDER BY, the term limit, the ORDER BY of a recursive WITH table, the tokens a
# number runs into, parameter numbers, names with bytes of 128 and up, an aggregate alias in
# a subquery inside an aggregate's arguments, and a volatile alias copied for each use
TERMS_ORDER = ",".join(["1"] * 2001)
TERMS_GROUP = ",".join(["a"] * 2001)
REC = "SELECT x FROM (WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c WHERE x < 3 ORDER BY {}) SELECT x FROM c)"
terms = [
    S("CREATE TABLE ra (id INTEGER PRIMARY KEY, a INTEGER, b INTEGER, t TEXT) STRICT"),
    S("INSERT INTO ra (a, b, t) VALUES (3, 1, 'x'), (1, 3, 'y'), (2, 2, 'z')"),
    S("SELECT a FROM ra ORDER BY TRUE"),
    S("SELECT a FROM ra ORDER BY FALSE DESC"),
    S("SELECT a FROM ra ORDER BY -TRUE, a"),
    S("SELECT a, count(*) FROM ra GROUP BY TRUE"),
    S("SELECT a, count(*) FROM ra GROUP BY FALSE"),
    S("SELECT a FROM ra UNION SELECT b FROM ra ORDER BY TRUE"),
    S(REC.format("TRUE")),
    S("SELECT a AS b FROM ra ORDER BY (b)"),
    S("SELECT a AS b FROM ra ORDER BY b COLLATE BINARY"),
    S("SELECT a AS b FROM ra ORDER BY ((b)) DESC"),
    S("SELECT a AS b FROM ra ORDER BY +b"),
    S("SELECT a AS b FROM ra UNION ALL SELECT b FROM ra ORDER BY (b)"),
    S("SELECT a FROM ra UNION ALL SELECT b FROM ra ORDER BY (a) DESC"),
    S(REC.format("(1) DESC")),
    S(REC.format("+1 DESC")),
    S(REC.format("-1")),
    S(REC.format("2")),
    S(REC.format("(x) DESC")),
    S(REC.format("1.0")),
    S("SELECT a FROM ra ORDER BY " + TERMS_ORDER),
    S("SELECT a FROM ra GROUP BY " + TERMS_GROUP),
    S("SELECT a FROM ra UNION SELECT b FROM ra ORDER BY " + TERMS_ORDER),
    S(REC.format(TERMS_ORDER)),
    S("SELECT count(*) FROM (SELECT a FROM ra ORDER BY " + ",".join(["1"] * 2000) + ")"),
    S("SELECT count(*) FROM (SELECT a FROM ra GROUP BY " + ",".join(["a"] * 2000) + ")"),
    S("SELECT 1abc"),
    S("SELECT 1a$b"),
    S("SELECT 1.5e3x9"),
    S("SELECT 1e"),
    S("SELECT 1e+"),
    S("SELECT 0x"),
    S("SELECT 12_3"),
    S("SELECT .5e"),
    S("SELECT 1.e5, 3e2, .5"),
    S("SELECT 1a\u00e9"),
    S("SELECT ?0"),
    S("SELECT ?32767"),
    S("SELECT ?99999999999999999999"),
    S("SELECT ?32766, ?"),
    S("SELECT ?32766, :a"),
    S("SELECT 1 AS \u00e9, 2 AS a\u00e9b"),
    S("SELECT \u00e9"),
    S("SELECT count(*) AS c FROM ra HAVING sum((SELECT c)) > 0"),
    S("SELECT count(*) AS C FROM ra HAVING max((SELECT (SELECT c))) > 0"),
    S("SELECT count(*) AS c FROM ra HAVING (SELECT c) > 0"),
    S("SELECT count(*) FROM (SELECT (SELECT random()) AS r FROM ra WHERE r = r)"),
    S("SELECT count(*) FROM (SELECT (SELECT random()) AS r FROM ra GROUP BY id HAVING r = r)"),
    S("SELECT count(*) FROM (SELECT (SELECT random()) AS r FROM ra AS x JOIN ra AS y ON r = r)"),
    S("SELECT count(*) FROM (SELECT (SELECT random()) AS r FROM ra WHERE (SELECT r) = (SELECT r))"),
    S("SELECT count(*) FROM (SELECT (SELECT random()) AS r FROM ra WHERE r IN (r))"),
    S("SELECT count(*) FROM (SELECT (SELECT random()) + 0 AS r FROM ra WHERE r = r)"),
    S("SELECT count(DISTINCT r) FROM (SELECT (SELECT random()) AS r FROM ra)"),
    S("SELECT count(*) FROM (SELECT (SELECT abs(random()) % 1) AS r FROM ra WHERE r = r)"),
    S("SELECT count(*) FROM (SELECT (SELECT 7) AS r FROM ra WHERE r = r AND r + r = 14)"),
]

# an OR clause beside ON CONFLICT, no target with two rows to change, and primary keys given twice
ROWS = "SELECT * FROM up ORDER BY id"
upserts = [
    S("CREATE TABLE up (id INTEGER PRIMARY KEY, a INTEGER UNIQUE, b INTEGER UNIQUE, n INTEGER DEFAULT 0) STRICT"),
    S("INSERT INTO up (id, a, b) VALUES (1, 1, 1), (2, 2, 2), (3, 3, 3)"),
    S("INSERT OR IGNORE INTO up (a, b) VALUES (9, 1) ON CONFLICT (a) DO UPDATE SET n = n + 1"),
    S("INSERT OR REPLACE INTO up (a, b) VALUES (9, 1) ON CONFLICT (a) DO UPDATE SET n = n + 1"),
    S(ROWS, None, True),
    S("INSERT INTO up (a, b) VALUES (2, 3) ON CONFLICT DO UPDATE SET n = n + 10"),
    S(ROWS, None, True),
    S("INSERT INTO up (a, b) VALUES (2, 3) ON CONFLICT (a) DO UPDATE SET n = n + 100"),
    S("INSERT INTO up (a, b) VALUES (2, 3)"),
    S(ROWS, None, True),
    S("CREATE TABLE up2 (a TEXT, b TEXT, PRIMARY KEY (a), PRIMARY KEY (b)) STRICT"),
    S("CREATE TABLE up2 (a TEXT PRIMARY KEY, b TEXT, PRIMARY KEY (b)) STRICT"),
]

# -0.0 in keys, % past the integers, NOT NULL constraints by column, NOT NULL columns added to an
# empty table, and row ids after negative ones
zeros = [
    S("CREATE TABLE z (a REAL, b INTEGER, n INTEGER, PRIMARY KEY (a, b)) STRICT"),
    S("INSERT INTO z VALUES (0.0, 1, 1)"),
    S("INSERT INTO z VALUES (-0.0, 1, 2)"),
    S("INSERT INTO z VALUES (-0.0, 1, 2) ON CONFLICT (a, b) DO UPDATE SET n = 9"),
    S("SELECT count(*), max(n) FROM z WHERE a = 0 AND b = 1"),
    S("UPDATE z SET a = -a"),
    S("SELECT a || '', a = 0.0 FROM z"),
    S("SELECT count(*) FROM z WHERE a = -0.0 AND b = 1"),
    S("SELECT 1e300 % 7, 7 % 1e300, -1e300 % 7, 1e300 % -1, 5.5 % 0.5, 1e300 % 1e300, -7.9 % 4"),
    S("CREATE TABLE m (r REAL CHECK (r % 7 <> 0), a INTEGER NOT NULL DEFAULT 1, b INTEGER NOT NULL DEFAULT 2, c INTEGER NOT NULL DEFAULT 3) STRICT"),
    S("INSERT INTO m (r) VALUES (1e300)"),
    S("INSERT INTO m (r) VALUES (8)"),
    S("UPDATE m SET c = NULL, a = NULL, b = NULL"),
    S("UPDATE OR REPLACE m SET c = NULL, a = NULL, b = 5"),
    S("SELECT * FROM m"),
    S("ALTER TABLE m ADD COLUMN d INTEGER NOT NULL"),
    S("DELETE FROM m"),
    S("ALTER TABLE m ADD COLUMN d INTEGER NOT NULL"),
    S("INSERT INTO m (r) VALUES (8)"),
    S("INSERT INTO m (rowid, d) VALUES (-5, 1)"),
    S("INSERT INTO m (d) VALUES (2)"),
    S("SELECT rowid AS r, d FROM m ORDER BY r"),
    S("DELETE FROM m"),
    S("INSERT INTO m (d) VALUES (2)"),
    S("SELECT rowid AS r, d FROM m"),
    S("CREATE TABLE f (id INTEGER PRIMARY KEY, a INTEGER NOT NULL DEFAULT (abs('7')), b TEXT NOT NULL UNIQUE DEFAULT (3 + 4), c INTEGER NOT NULL DEFAULT 1) STRICT"),
    S("INSERT OR REPLACE INTO f VALUES (1, NULL, NULL, 1)"),
    S("SELECT id, a, typeof(a), b, typeof(b) FROM f WHERE b = '7' AND a < 8"),
    S("INSERT INTO f VALUES (2, 5, 'x', 1)"),
    S("UPDATE OR REPLACE f SET b = NULL, a = NULL WHERE id = 2"),
    S("SELECT id, a, typeof(a), b, typeof(b) FROM f WHERE b = '7' AND a < 8"),
    S("UPDATE f SET c = NULL, id = NULL"),
    S("UPDATE OR IGNORE f SET c = NULL, id = 'x'"),
    S("UPDATE OR IGNORE f SET id = 'x', c = NULL"),
    S("INSERT INTO f VALUES (2, 1, 'y', 1) ON CONFLICT (id) DO UPDATE SET c = NULL, id = NULL"),
    S("SELECT id, c FROM f"),
    S("SELECT '5e1' % 7, '1e30' % 7, 7 % '5e1', '5.9' % 4, ' -17x' % 5, 5.9 % '3.9', -9223372036854775807 % '5e1', -9223372036854775807 % 3.0, 7 % 9223372036854775807.0"),
]

# the value a test looks at against things of other types: BETWEEN converts it for each bound, CASE
# for each WHEN, and IN converts only the list
sides = [
    S("CREATE TABLE s (a TEXT, n INTEGER, r REAL) STRICT"),
    S("INSERT INTO s VALUES ('10', 10, 10.0), ('9', 100, 9.5), ('x', 5, -1.0), (NULL, 10, NULL)"),
]
_ends = ["a", "n", "r", "'10'", "10", "'9'", "60.0", "+n", "CAST(n AS TEXT)", "NULL"]
_tests = [f"{x} BETWEEN {y} AND {z}" for x in _ends[:8] for y in _ends for z in _ends]
_tests += [f"CASE {x} WHEN {y} THEN 1 WHEN {z} THEN 2 ELSE 0 END" for x in _ends for y in _ends[:7] for z in _ends[:7]]
_tests += [f"{x} IN ({y}, {z})" for x in _ends for y in _ends[:7] for z in _ends[:7]]
sides += [S("SELECT " + ", ".join(_tests[i : i + 40]) + " FROM s") for i in range(0, len(_tests), 40)]
sides += [
    S("SELECT count(*) FROM s WHERE 50 BETWEEN a AND 60"),
    S("SELECT '10' BETWEEN (SELECT n FROM s) AND 11, 10 IN ((SELECT a FROM s), 3), CASE '10' WHEN (SELECT n FROM s) THEN 1 ELSE 0 END"),
    S("SELECT (SELECT n FROM s) BETWEEN '9' AND '11', (SELECT a FROM s) IN (10, 3), CASE (SELECT a FROM s) WHEN 10 THEN 1 ELSE 0 END"),
    S("SELECT CASE n WHEN ? THEN 'y' ELSE 'n' END, CASE a WHEN ? THEN 'y' ELSE 'n' END FROM s", ["10", 10]),
    S("SELECT 10 IN ((SELECT n FROM s)), 5 IN ((SELECT n FROM s)), 7 NOT IN ((SELECT n FROM s)), 7 NOT IN (((SELECT a FROM s))), a IN ((SELECT n FROM s)) FROM s"),
    S("SELECT count(*) FROM s WHERE n NOT IN ((SELECT n FROM s WHERE r > 0))"),
    S("SELECT n FROM s AS o WHERE n IN ((SELECT n FROM s WHERE s.n = o.n AND a > 1))"),
    S("SELECT 10 = (SELECT a FROM s WHERE a = '10' UNION ALL SELECT n FROM s), n = (SELECT a FROM s UNION ALL SELECT n FROM s) FROM s"),
    S("SELECT n BETWEEN (SELECT a FROM s UNION ALL SELECT n FROM s) AND 200, CASE n WHEN (SELECT a FROM s UNION ALL SELECT n FROM s) THEN 1 ELSE 0 END FROM s"),
    S("SELECT replace(5.5, '', NULL), typeof(replace(5, '', 'x')), replace(NULL, '', 'x'), replace('ab', 'b', NULL)"),
    S("SELECT 'not json' -> NULL"),
    S("SELECT '[1]' -> NULL, NULL -> 'a'"),
    S("SELECT count(*) filter FROM s"),
    S("SELECT count(*) over FROM s"),
]

# columns that give numbers and text, IS TRUE, and the new row of an upsert in a subquery
_blend = "(SELECT n AS v FROM bl UNION ALL SELECT a FROM bl)"
_one = "(SELECT n FROM bl WHERE id = 1 UNION ALL SELECT a FROM bl WHERE id = 99)"
blends = [
    S("CREATE TABLE bl (id INTEGER PRIMARY KEY, a TEXT, n INTEGER) STRICT"),
    S("INSERT INTO bl VALUES (1, '10', 10), (2, '2', 3), (3, 'x', 2), (5, '05', 5)"),
    S(f"SELECT bl.id, u.v, typeof(u.v) FROM bl JOIN {_blend} u ON u.v = bl.a"),
    S(f"SELECT bl.id, u.v, typeof(u.v) FROM bl JOIN {_blend} u ON u.v = bl.n"),
    S(f"WITH u AS {_blend} SELECT bl.id, u.v FROM bl JOIN u ON u.v BETWEEN bl.a AND '5'"),
    S(f"SELECT v, v = '10', v = 10, v IN ('10', '2'), v IN (10, 2), v IN (SELECT a FROM bl), v IN (SELECT n FROM bl), CASE v WHEN '2' THEN 'text' WHEN 2 THEN 'number' END FROM {_blend}"),
    S(f"SELECT id FROM bl WHERE EXISTS (SELECT 1 FROM {_blend} WHERE v = bl.a AND typeof(v) = 'integer')"),
    S("SELECT v, v = '10' FROM (SELECT v FROM (SELECT n AS v FROM bl UNION SELECT a FROM bl))"),
    S("WITH RECURSIVE t(x) AS (SELECT CAST('5' AS TEXT) UNION ALL SELECT x + 1 FROM t WHERE x + 0 < 8) SELECT x, typeof(x), x = 6, x = '6', x > '6' FROM t"),
    S("WITH RECURSIVE t(x) AS (SELECT a FROM bl WHERE id = 5 UNION ALL SELECT x + 1 FROM t WHERE x < 8) SELECT x, typeof(x) FROM t"),
    S("WITH RECURSIVE t(x) AS (SELECT n FROM bl WHERE id = 5 UNION ALL SELECT x || '1' FROM t LIMIT 3) SELECT x, typeof(x), x = '51', x = 51 FROM t"),
    S("WITH RECURSIVE t(id, path) AS (SELECT id, n FROM bl WHERE id = 1 UNION ALL SELECT bl.id, path || '/' || bl.n FROM bl JOIN t ON bl.id = t.id + 1) SELECT id, path, path = '10/3' FROM t"),
    S("WITH RECURSIVE t(d, x, y) AS (SELECT 1, n, a FROM bl WHERE id = 2 UNION ALL SELECT d + 1, y, x FROM t WHERE d < 4) SELECT d, x, y, x = '2', y = 3 FROM t"),
    S(f"SELECT a IN ({_one}, 'zz'), {_one} IN (SELECT 10), {_one} IN (SELECT '10'), '10' = (SELECT {_one}), 10 = (SELECT {_one}), a IN ({_one}, 'y', 'z') FROM bl"),
    S(f"SELECT x = '10', x = 10, x IN ('10'), x IN (10), x IN (10.0), x IN (10.0, 1, 2), x BETWEEN 9 AND 11, x < 9 FROM (SELECT {_one} AS x)"),
    S(f"SELECT {_one} AS x, '10' = (SELECT x), 10 IN (SELECT x) FROM bl"),
    S("SELECT 2 IS TRUE, 2 IS NOT TRUE, 0 IS TRUE, 0 IS FALSE, 0.5 IS TRUE, -1 IS NOT FALSE, NULL IS TRUE, NULL IS NOT TRUE, NULL IS FALSE, NULL IS NOT FALSE"),
    S("SELECT 'a' IS TRUE, '2' IS TRUE, '' IS FALSE, 2 IS (TRUE), 2 IS ((FALSE)), 2 IS +TRUE, 2 = TRUE, TRUE IS 2, 2 IS 1"),
    S("SELECT 2 IS DISTINCT FROM TRUE, 2 IS NOT DISTINCT FROM TRUE, NULL IS DISTINCT FROM FALSE, 2 IS TRUE IS TRUE, NOT 2 IS TRUE"),
    S("SELECT id, (n > 3) IS TRUE, (a > 'a') IS NOT FALSE FROM bl WHERE n IS TRUE ORDER BY n IS NOT TRUE, id"),
    S("CREATE TABLE up (id INTEGER PRIMARY KEY, n INTEGER) STRICT"),
    S("INSERT INTO up VALUES (1, 1), (2, 2)"),
    S("INSERT INTO up VALUES (1, 4), (3, 3), (2, 9) ON CONFLICT (id) DO UPDATE SET n = (SELECT max(n) FROM bl WHERE id <= excluded.n) WHERE excluded.n > (SELECT min(n) FROM up)"),
    S("SELECT * FROM up ORDER BY id"),
    S("INSERT INTO up VALUES (1, 7), (2, 8) ON CONFLICT (id) DO UPDATE SET n = (SELECT count(*) FROM up AS o WHERE o.n < (SELECT excluded.n + up.id)) RETURNING id, n"),
    S("INSERT INTO up VALUES (1, 7) ON CONFLICT (id) DO UPDATE SET n = (SELECT max(n) FROM bl WHERE id <= excluded.m)"),
    S("INSERT INTO up VALUES (1, 7) ON CONFLICT (id) DO UPDATE SET n = (SELECT excluded.n FROM bl AS excluded WHERE excluded.id = 2)"),
    S("SELECT * FROM up ORDER BY id"),
    S("SELECT id FROM bl ORDER BY id DESC LIMIT 2"),
    S("SELECT n, id AS k FROM bl ORDER BY k DESC, n LIMIT 2 OFFSET 1"),
    S("SELECT id FROM bl WHERE id BETWEEN 'x' AND 5"),
    S("SELECT id FROM bl WHERE id > '1' AND id <= (SELECT max(n) FROM bl WHERE n < 10)"),
]

# a compound select whose first SELECT gives a REAL column, whose integers a subquery in FROM reads as
# REALs, and the type of a recursive table's own column read through a subquery
_real = "SELECT c AS v FROM re UNION ALL SELECT n FROM re"
reals = [
    S("CREATE TABLE re (id INTEGER PRIMARY KEY, c REAL, n INTEGER, a TEXT) STRICT"),
    S("INSERT INTO re VALUES (1, 1.5, 1, '1'), (2, 2.0, 7, '2.0'), (3, NULL, 9007199254740993, 'z'), (4, 1.0, 4, '05')"),
    S(f"SELECT v, typeof(v), v / 2, v || '' FROM ({_real})"),
    S("SELECT v, typeof(v) FROM (SELECT c AS v FROM re UNION SELECT n FROM re)"),
    S(f"SELECT typeof(v) FROM ({_real} LIMIT 100)"),
    S(f"WITH u AS ({_real}) SELECT v / 2 FROM u WHERE v > 3"),
    S(f"WITH u(v) AS ({_real}) SELECT typeof(v), count(*), sum(v), max(v) FROM u GROUP BY 1"),
    S(f"SELECT typeof(v) FROM (SELECT v FROM ({_real}))"),
    S(f"SELECT typeof(v) FROM (SELECT * FROM ({_real}) UNION ALL SELECT id FROM re)"),
    S(f"SELECT re.id, u.v, typeof(u.v) FROM re LEFT JOIN ({_real}) u ON u.v = re.id"),
    S(_real),
    S("SELECT typeof(v) FROM (SELECT n AS v FROM re UNION ALL SELECT c FROM re)"),
    S("SELECT typeof(v) FROM (SELECT CAST(n AS REAL) AS v FROM re UNION ALL SELECT n FROM re)"),
    S("SELECT typeof(v) FROM (SELECT (CAST(n AS REAL)) AS v FROM re UNION ALL SELECT n FROM re)"),
    S("SELECT typeof(v) FROM (SELECT (SELECT CAST(n AS REAL) FROM re) AS v UNION ALL SELECT n FROM re)"),
    S("SELECT typeof(v) FROM (SELECT v FROM (SELECT CAST(n AS REAL) AS v FROM re) UNION ALL SELECT n FROM re)"),
    S("SELECT typeof(v) FROM (SELECT 1.5 AS v UNION ALL SELECT n FROM re)"),
    S("SELECT typeof(v) FROM (SELECT c + 0 AS v FROM re UNION ALL SELECT n FROM re)"),
    S("SELECT typeof(v) FROM (SELECT (c) AS v FROM re UNION ALL SELECT n + 0 FROM re UNION ALL SELECT NULL)"),
    S("SELECT typeof(v) FROM (SELECT c AS v FROM re UNION ALL SELECT a FROM re UNION ALL SELECT n FROM re)"),
    S("SELECT typeof(v) FROM (SELECT (SELECT c FROM re) AS v UNION ALL SELECT n FROM re)"),
    S("SELECT typeof(x) FROM (SELECT (SELECT n FROM re WHERE id = 1 UNION ALL SELECT c FROM re WHERE id = 99) AS x)"),
    S("SELECT typeof((SELECT n FROM re WHERE id = 1 UNION ALL SELECT c FROM re WHERE id = 99))"),
    S("SELECT typeof((SELECT c FROM re WHERE id = 99 UNION ALL SELECT n FROM re))"),
    S(f"SELECT id, (SELECT typeof(v) || v / 2 FROM ({_real} LIMIT 100) WHERE v = re.id) FROM re"),
    S("SELECT typeof(v) FROM (SELECT (SELECT v FROM (SELECT CAST(n AS REAL) AS v FROM re UNION ALL SELECT 1)) AS v UNION ALL SELECT n FROM re)"),
    S("SELECT typeof(v) FROM (SELECT v FROM (SELECT CAST(n AS REAL) AS v FROM re UNION ALL SELECT 2 LIMIT 9) UNION ALL SELECT n FROM re)"),
    S("WITH RECURSIVE t(x) AS (SELECT c FROM re WHERE id = 4 UNION ALL SELECT CAST(x AS INTEGER) + 1 FROM t WHERE x < 4) SELECT x, typeof(x), x / 2 FROM t"),
    S("WITH RECURSIVE t(d, x) AS (SELECT 0, c FROM re WHERE id = 1 UNION SELECT d + 1, d FROM t WHERE d < 3 ORDER BY 2) SELECT d, x, typeof(x) FROM t"),
    S("CREATE TABLE re2 (v REAL, w TEXT) STRICT"),
    S(f"INSERT INTO re2 SELECT v, typeof(v) FROM ({_real})"),
    S("SELECT * FROM re2 ORDER BY rowid"),
    S("WITH RECURSIVE t(d, x, y) AS (SELECT 0, n, id FROM re WHERE id = 4 UNION ALL SELECT d + 1, (SELECT y), CAST(y AS TEXT) FROM t WHERE d < 1) SELECT x, y, x = y FROM t"),
    S("WITH RECURSIVE t(d, x, y) AS (SELECT 0, n, id FROM re WHERE id = 4 UNION ALL SELECT d + 1, y, CAST(y AS TEXT) FROM t WHERE d < 1) SELECT x, y, x = y FROM t"),
    S("WITH RECURSIVE t(d, x, y) AS (SELECT 0, n, a FROM re WHERE id = 4 UNION ALL SELECT d + 1, (SELECT (SELECT y)), (SELECT x) FROM t WHERE d < 3) SELECT x, y, x = y, x = '4', y = 4, x IN (4), y IN ('4') FROM t"),
    S("WITH RECURSIVE t(d, x, y) AS (SELECT 0, id, n FROM re WHERE id = 4 UNION ALL SELECT d + 1, (SELECT y UNION ALL SELECT 1), y || '' FROM t WHERE d < 2) SELECT x, y, x = y, x = '4' FROM t"),
]

SCHEMAS = [(["n0", 'q"t'], numbers), (["v1"], in_lists + likes + utf), (["big2", "e2"], big), (["f"], limits), (["c3"], conversions), (["bc", "bj"], bare), (["o9"], operands), (["s"], sides), (["bl", "up"], blends), (["re", "re2"], reals), (["ra"], terms), (["up", "up2"], upserts), (["z", "m", "f"], zeros)]


def main():
    os.makedirs(OUT, exist_ok=True)
    corpus = []
    total = 0
    for i, (tables, stmts) in enumerate(SCHEMAS):
        res = run(stmts)
        total += len(res)
        corpus.append({"schema": i, "tables": tables, "results": res})
        write_luau(OUT, i, "regress.py", tables, stmts)
    errors = write_json(OUT, corpus)
    print(f"{len(SCHEMAS)} schemas, {total} statements ({errors} errors in SQLite), SQLite {sqlite3.sqlite_version}")


main()
