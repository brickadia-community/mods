"""SQLite oracle for result column aliases in WHERE and ON: an alias standing for its
expression (worked out again at each use), a table column of the same name coming first,
aliases read by subqueries there (and an inner alias over an outer column), aggregates and
the "misuse of aggregate" errors, joins, compound selects (each SELECT with its own
aliases), WITH tables, recursive ones included, subqueries of UPDATE, DELETE, and INSERT
... SELECT, CREATE TABLE ... AS, two result columns of one alias, parameters, and lookups by
row id and index through an alias. Writes the same corpus format as gen.py.

usage: python -I alias_gen.py <out dir> [schemas] [statements per schema] [seed]

Results compare as multisets unless a statement ends with a total ORDER BY. random() is
used only where every outcome but one has a chance below 2^-50.
"""
import os
import random
import sqlite3
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from corpus import result, write_json, write_luau  # noqa: E402

OUT = sys.argv[1]
SCHEMAS = int(sys.argv[2]) if len(sys.argv) > 2 else 6
PER = int(sys.argv[3]) if len(sys.argv) > 3 else 50
SEED = int(sys.argv[4]) if len(sys.argv) > 4 else 1
rng = random.Random(SEED)

INTS = [None, -2, -1, 0, 1, 2, 2, 3, 4, 5, 7, 9]
TEXTS = [None, "1", "2", "3", "2.5", "a", "B", "abc", "", "x y", "10", "k0"]
REALS = [None, -1.5, 0.0, 0.5, 1.0, 2.0, 2.5, 3.0, 4.25, 6.0]


class Schema:
    """t (id, a INTEGER, b TEXT, c REAL), with an index on a in even schemas; u (id,
    x INTEGER, a INTEGER, y TEXT), whose a and id are t's names too; v (id, p INTEGER,
    q TEXT); and the free name c for CREATE TABLE ... AS."""

    def __init__(self, i):
        self.i = i
        self.t, self.u, self.v, self.c = f"t{i}", f"u{i}", f"v{i}", f"c{i}"
        self.con = sqlite3.connect(":memory:", isolation_level=None)
        self.stmts = []
        self.results = []

    def add(self, sql, params=None, ordered=False):
        r = result(self.con, sql, params, ordered, not sql.startswith(("CREATE", "DROP")))
        self.stmts.append((sql, params, ordered))
        self.results.append(r)
        return r["ok"]

    def setup(self):
        t, u, v, i = self.t, self.u, self.v, self.i
        self.add(f"CREATE TABLE {t} (id INTEGER PRIMARY KEY, a INTEGER, b TEXT, c REAL) STRICT")
        self.add(f"CREATE TABLE {u} (id INTEGER PRIMARY KEY, x INTEGER, a INTEGER, y TEXT) STRICT")
        self.add(f"CREATE TABLE {v} (id INTEGER PRIMARY KEY, p INTEGER, q TEXT) STRICT")
        if i % 2 == 0:
            self.add(f"CREATE INDEX {t}_a ON {t} (a)")
        for _ in range(rng.randint(6, 10)):
            self.add(f"INSERT INTO {t} (a, b, c) VALUES (?, ?, ?)", [rng.choice(INTS), rng.choice(TEXTS), rng.choice(REALS)])
        for _ in range(rng.randint(4, 7)):
            self.add(f"INSERT INTO {u} (x, a, y) VALUES (?, ?, ?)", [rng.choice(INTS), rng.choice(INTS), rng.choice(TEXTS)])
        for _ in range(rng.randint(3, 5)):
            self.add(f"INSERT INTO {v} (p, q) VALUES (?, ?)", [rng.choice(INTS), rng.choice(TEXTS)])


def n():
    return rng.choice([0, 1, 2, 3, 4])


def texpr(s):
    """An expression over t's columns for an alias."""
    t, u = s.t, s.u
    return rng.choice([
        "a + 1", "a * 2", "-a", "b", "b || 'z'", "c", "c * 2", "coalesce(a, 0)", "abs(a)",
        "a % 3", "id", "id * 10", "length(b)", "typeof(b)", "upper(b)", "CAST(a AS TEXT)",
        "CASE WHEN a > 2 THEN 'hi' ELSE 'lo' END", "a IS NULL", "nullif(a, 2)", "a + c",
        "iif(a > 1, b, NULL)", f"{t}.a - 1", "(a)",
        f"(SELECT max(x) FROM {u} WHERE {u}.x <= {t}.a)",
        f"(SELECT count(*) FROM {u})",
        f"(SELECT y FROM {u} WHERE {u}.id = {t}.id)",
        f"(SELECT count(*) FROM {u} WHERE {u}.a = {t}.a)",
    ])


def cond(s, k):
    """A condition on the alias k."""
    u = s.u
    return rng.choice([
        f"{k} > {n()}", f"{k} < {n()}", f"{k} = {n()}", f"{k} >= '{n()}'", f"{k} IS NULL",
        f"{k} IS NOT NULL", f"{k} BETWEEN 1 AND 4", f"{k} IN (1, 2, 'a', 'lo')",
        f"{k} NOT IN (0, 3)", f"{k} LIKE '%a%'", f"NOT {k}", f"{k}", f"{k} + 1 > {n()}",
        f"{k} = {k}", f"{k} <> 2 AND id > {n()}", f"{k} || '' = '{n()}'",
        f"CASE {k} WHEN 2 THEN 1 ELSE 0 END", f"{k} IN (SELECT x FROM {u})",
        f"EXISTS (SELECT 1 FROM {u} WHERE {u}.x = {k})",
        f"(SELECT count(*) FROM {u} WHERE {u}.x < {k}) > 1",
        f"{k} = (SELECT max(x) FROM {u})", f"coalesce({k}, 0) > {n()}",
        f"{k} > 1 OR {k} IS NULL", f"({k}) * ({k}) > {n()}", f"typeof({k}) = 'integer'",
        f"{k} GLOB '*b*'", f"-{k} < 0",
    ])


def order(ordered):
    return " ORDER BY id" if ordered else ""


# --- forms -------------------------------------------------------------------------------

def f_basic(s):
    t = s.t
    ordered = rng.random() < 0.4
    kind = rng.randint(0, 4)
    if kind == 0:
        s.add(f"SELECT {texpr(s)} AS k FROM {t} WHERE {cond(s, 'k')}{order(ordered)}", ordered=ordered)
    elif kind == 1:
        s.add(f"SELECT id, {texpr(s)} AS k FROM {t} WHERE {cond(s, 'k')}{order(ordered)}", ordered=ordered)
    elif kind == 2:
        s.add(f"SELECT *, {texpr(s)} AS k FROM {t} WHERE {cond(s, 'k')}{order(ordered)}", ordered=ordered)
    elif kind == 3:
        s.add(f"SELECT {texpr(s)} AS k, {texpr(s)} AS m FROM {t} WHERE {cond(s, 'k')} AND {cond(s, 'm')}{order(ordered)}", ordered=ordered)
    else:
        # quoted and differently cased names
        name, use = rng.choice([("K", "k"), ("k", "K"), ('"k"', "k"), ("k", '"k"'), ("[k]", "k"), ('"two words"', '"two words"'), ("'k'", "k")])
        s.add(f"SELECT {texpr(s)} AS {name} FROM {t} WHERE {cond(s, use)}{order(ordered)}", ordered=ordered)


def f_shadow(s):
    t, u = s.t, s.u
    s.add(rng.choice([
        f"SELECT a + 10 AS a FROM {t} WHERE a > {n()}",
        f"SELECT -a AS a, id FROM {t} WHERE a < {n()} ORDER BY id",
        f"SELECT b || 'q' AS b FROM {t} WHERE b = 'aq'",
        f"SELECT b || 'q' AS b FROM {t} WHERE b = 'a'",
        f"SELECT id + 100 AS id FROM {t} WHERE id > {n()}",
        f"SELECT a AS rowid FROM {t} WHERE rowid = {n()}",
        f"SELECT a AS oid FROM {t} WHERE oid > {n()}",
        f"SELECT a AS c FROM {t} WHERE c > {n()}",
        f"SELECT c AS a, a AS c FROM {t} WHERE a > 1 AND c > 1",
        f"SELECT x AS a FROM {t} JOIN {u} ON {u}.id = {t}.id WHERE a > 1",
        f"SELECT {t}.a AS id FROM {t}, {u} WHERE id > 2",
        f"SELECT {t}.a AS z FROM {t}, {u} WHERE z > 2 AND {u}.id = 1",
        f"SELECT x AS b FROM {t} JOIN {u} ON {u}.id = {t}.id WHERE b > '1'",
        f"SELECT a AS k FROM {t} WHERE {t}.k > 0",
        f"SELECT a AS k FROM {t} AS q WHERE q.k > 0",
        f"SELECT a AS k FROM {t} AS q WHERE k > {n()}",
        f"SELECT q.a AS a FROM {t} AS q WHERE a > {n()}",
    ]))


def f_outer(s):
    t, u, v = s.t, s.u, s.v
    s.add(rng.choice([
        # an inner alias over an outer column of its name
        f"SELECT id, (SELECT {u}.x AS b FROM {u} WHERE b > {n()} ORDER BY {u}.id LIMIT 1) FROM {t}",
        f"SELECT id, (SELECT {u}.x * 0 + {n()} AS c FROM {u} WHERE c = {t}.a LIMIT 1) FROM {t}",
        f"SELECT id, (SELECT {u}.id AS b FROM {u} WHERE b = 'a' LIMIT 1) FROM {t}",
        f"SELECT id FROM {t} WHERE EXISTS (SELECT {u}.x AS c FROM {u} WHERE c > {t}.a)",
        # an outer alias read by a subquery in WHERE
        f"SELECT a AS k FROM {t} WHERE EXISTS (SELECT 1 FROM {u} WHERE {u}.x = k)",
        f"SELECT a * 2 AS k FROM {t} WHERE (SELECT count(*) FROM {u} WHERE {u}.x < k) > {n()}",
        f"SELECT a AS k FROM {t} WHERE k IN (SELECT k FROM {u})",
        f"SELECT a AS k FROM {t} WHERE k IN (SELECT {u}.x AS k FROM {u} WHERE k > 1)",
        f"SELECT a AS x FROM {t} WHERE EXISTS (SELECT 1 FROM {u} WHERE x = {n()})",
        f"SELECT b AS y FROM {t} WHERE EXISTS (SELECT 1 FROM {u} WHERE y = {t}.b)",
        f"SELECT a AS k FROM {t} WHERE EXISTS (SELECT {u}.x AS k FROM {u} WHERE k = {n()} AND {t}.a > 0)",
        f"SELECT a * 2 AS k FROM {t} WHERE EXISTS (SELECT 1 FROM {u} WHERE EXISTS (SELECT 1 FROM {v} WHERE {v}.p = k))",
        f"SELECT a AS k FROM {t} WHERE (SELECT k) > 1",
        f"SELECT a AS k FROM {t} WHERE (SELECT m FROM (SELECT k AS m)) = 2",
        f"SELECT b AS k FROM {t} WHERE {n()} = (SELECT count(*) FROM {u} WHERE {u}.y = k)",
        f"SELECT a AS k FROM {t} WHERE k = (SELECT max(x) FROM {u} WHERE {u}.x < k)",
        f"SELECT id, (SELECT {t}.a + {u}.x AS z FROM {u} WHERE z > 3 ORDER BY {u}.id LIMIT 1) FROM {t}",
        f"SELECT id, (SELECT count(*) FROM {u} WHERE {u}.x = (SELECT {t}.a AS w WHERE w > 0)) FROM {t}",
        f"SELECT (SELECT max(x) FROM {u} WHERE {u}.id <= {t}.id) AS m FROM {t} WHERE m > {n()}",
        f"SELECT a AS k FROM {t} WHERE (SELECT y FROM {u} WHERE {u}.x = k ORDER BY {u}.id LIMIT 1) IS NOT NULL",
        f"SELECT id FROM {t} WHERE a IN (SELECT {u}.a * 1 AS a FROM {u} WHERE a > 1)",
        f"SELECT id FROM {t} WHERE a IN (SELECT x + 1 AS a FROM {u} WHERE a > 1)",
    ]))


def f_agg(s):
    t, u = s.t, s.u
    k = n()
    s.add(rng.choice([
        f"SELECT a % 3 AS g, count(*) AS n FROM {t} WHERE g IS NOT NULL GROUP BY g ORDER BY g",
        f"SELECT b AS g, sum(a) AS s FROM {t} WHERE g > '1' GROUP BY b HAVING s > 0 ORDER BY g",
        f"SELECT a AS g, count(*) AS n FROM {t} WHERE g > {k} GROUP BY a HAVING n > 0 ORDER BY 1",
        f"SELECT count(*) AS n, a AS x FROM {t} WHERE x > {k}",
        f"SELECT max(c) AS m, a + 1 AS k FROM {t} WHERE k > {k}",
        f"SELECT (SELECT count(*) FROM {u}) AS m FROM {t} WHERE m > {k}",
        f"SELECT (SELECT count(*) FROM {u} WHERE {u}.x > {t}.a) AS m FROM {t} WHERE m > 0",
        f"SELECT a, count(*) AS n FROM {t} GROUP BY a HAVING EXISTS (SELECT 1 FROM {u} WHERE {u}.id = n) ORDER BY a",
        # misuse
        f"SELECT count(*) AS n FROM {t} WHERE n > {k}",
        f"SELECT COUNT(*) AS n FROM {t} WHERE n",
        f"SELECT a, sum(a) AS s FROM {t} WHERE s > 0 GROUP BY a",
        f"SELECT Max(a) AS m FROM {t} WHERE m > 0",
        f"SELECT count(DISTINCT a) AS n FROM {t} WHERE n > 1",
        f"SELECT group_concat(b) AS n FROM {t} WHERE n IS NULL",
        f"SELECT coalesce(NULL, total(c)) AS n FROM {t} WHERE n > 0",
        f"SELECT 1 + max(a) * count(*) AS n FROM {t} WHERE n > 0",
        f"SELECT count(*) + max(a) AS n FROM {t} WHERE n > 0",
        f"SELECT count(*) AS n, max(a) AS m FROM {t} WHERE " + rng.choice(["n > 0 AND m > 0", "m > 0 AND n > 0", "m > 0 OR n > 0", "n > m", "m > n", "id = n AND m", "n = id AND m", "a > 0 AND n", "m IS NULL AND n IS NULL"]),
        f"SELECT count(*) AS n, sum(a) AS s, max(a) AS m FROM {t} WHERE " + rng.choice(["s AND m", "m AND s", "s + m", "s AND m AND a > 0", "a > 0 AND s AND m", "m AND n + s", "s AND id = m", "n + s", "s + n", "s AND n"]),
        f"SELECT count(*) AS n, sum(1) AS s FROM {t} WHERE " + rng.choice(["n AND s", "s AND n"]),
        f"SELECT count(*) FROM {t} WHERE count(*) > 0",
        f"SELECT count(*) AS n FROM {t} WHERE n > 0 AND max(a) > 0",
        f"SELECT count(*) AS n FROM {t} WHERE max(a) > 0 AND n > 0",
        f"SELECT a FROM {t} WHERE count(*) > 0",
        f"SELECT a AS k FROM {t} WHERE COUNT(*) > 0",
        f"SELECT count(*) AS n FROM {t} WHERE EXISTS (SELECT 1 FROM {u} WHERE {u}.id = n)",
        f"SELECT count(*) AS n FROM {t} WHERE (SELECT n) > 0",
        f"SELECT count(*) AS n FROM {t} WHERE (SELECT n) AND a",
        f"SELECT count(*) AS n, sum(a) AS s FROM {t} WHERE (SELECT 1 FROM {u} WHERE {u}.id = n) AND s",
        f"SELECT 1 FROM {u} WHERE (SELECT count(*) AS n FROM {t} WHERE n > 0)",
        f"SELECT count(*) AS n FROM {t} WHERE n > 0 ORDER BY nope",
        f"SELECT count(*) AS n FROM {t} WHERE n > 0 AND nope",
        f"SELECT count(*) AS n FROM {t} WHERE n > 0 GROUP BY count(*)",
        f"SELECT count(*) AS n FROM {t} WHERE n > 0 HAVING max(nope)",
        # an alias of an alias, and an alias in its own definition
        f"SELECT a + k AS k FROM {t} WHERE k > 0",
        f"SELECT a AS k, k + 1 AS m FROM {t} WHERE m > 0",
        f"SELECT a AS k, (SELECT k) AS m FROM {t} WHERE m = 1",
        f"SELECT a AS k FROM {t} WHERE k > 0 LIMIT k",
    ]))


def f_compound(s):
    t, u = s.t, s.u
    s.add(rng.choice([
        f"SELECT a AS k FROM {t} WHERE k > {n()} UNION SELECT x AS k FROM {u} WHERE k < {n()} ORDER BY 1",
        f"SELECT a AS k FROM {t} WHERE k > 1 UNION ALL SELECT x * 10 AS m FROM {u} WHERE m > 10",
        f"SELECT b AS k FROM {t} WHERE k IS NOT NULL INTERSECT SELECT y AS k FROM {u} WHERE k IS NOT NULL",
        f"SELECT a AS k FROM {t} WHERE k IS NOT NULL EXCEPT SELECT x AS j FROM {u} WHERE j > 0 ORDER BY 1",
        f"SELECT a AS k FROM {t} WHERE k > 1 UNION SELECT x * 10 AS m FROM {u} WHERE k > 10",
        f"SELECT a AS k FROM {t} UNION SELECT x AS m FROM {u} WHERE m = k",
        f"SELECT a AS a2 FROM {t} WHERE a2 = 2 UNION ALL SELECT a2 FROM (SELECT 1 AS a2)",
        f"SELECT id FROM {t} WHERE id IN (SELECT x AS k FROM {u} WHERE k > 0 UNION SELECT p AS k FROM {s.v} WHERE k < 3)",
        f"SELECT * FROM (SELECT a + 1 AS k FROM {t} WHERE k > 2 UNION SELECT x - 1 AS k FROM {u} WHERE k < 2) ORDER BY 1",
    ]), ordered=False)


def f_with(s):
    t, u = s.t, s.u
    s.add(rng.choice([
        f"WITH w AS (SELECT a * 2 AS d FROM {t} WHERE d > {n()}) SELECT * FROM w",
        f"WITH w AS (SELECT a * 2 AS d FROM {t} WHERE d > {n()}) SELECT d + 1 AS e FROM w WHERE e < 9",
        f"WITH w(q) AS (SELECT a * 3 AS z FROM {t} WHERE z > 3) SELECT * FROM w WHERE q > 6",
        f"WITH w(q) AS (SELECT a * 3 AS z FROM {t} WHERE q > 3) SELECT * FROM w",
        f"WITH RECURSIVE r(n) AS (SELECT 1 UNION ALL SELECT n + 1 AS m FROM r WHERE m < {n() + 3}) SELECT n FROM r",
        f"WITH RECURSIVE r(n) AS (SELECT 1 UNION SELECT n * 2 AS m FROM r WHERE m <= 64) SELECT n FROM r",
        f"WITH w AS (SELECT x AS k FROM {u} WHERE k > 0) SELECT id FROM {t} WHERE a IN (SELECT k FROM w)",
        f"SELECT id FROM {t} WHERE EXISTS (WITH w AS (SELECT x + 0 AS k FROM {u} WHERE k = {t}.a) SELECT * FROM w)",
        f"WITH w AS (SELECT a AS k FROM {t}) SELECT k * 2 AS k2 FROM w WHERE k2 > {n()}",
        f"WITH w AS (SELECT a AS k FROM {t}) SELECT k AS z FROM w WHERE z IN (SELECT z FROM {u})",
    ]))


def f_join(s):
    t, u, v = s.t, s.u, s.v
    s.add(rng.choice([
        f"SELECT {t}.a AS k, {u}.x AS m FROM {t} JOIN {u} ON {u}.x = k WHERE m > {n() - 1}",
        f"SELECT {t}.a * 2 AS k FROM {t} JOIN {u} ON {u}.x = k",
        f"SELECT {t}.a * 2 AS k FROM {t} LEFT JOIN {u} ON {u}.x = k",
        f"SELECT {u}.x AS m FROM {t} JOIN {u} ON {t}.a = m",
        f"SELECT {u}.x AS m FROM {t} LEFT JOIN {u} ON {t}.a = m",
        f"SELECT {u}.x AS m FROM {t} JOIN {u} ON m = {n()}",
        f"SELECT {u}.x AS m FROM {t} LEFT JOIN {u} ON {u}.id = {t}.id WHERE m IS NULL",
        f"SELECT {u}.x AS m FROM {t} LEFT JOIN {u} ON {u}.id = {t}.id AND m > {n()}",
        f"SELECT {u}.x AS m, {t}.id FROM {t} JOIN {u} ON {u}.id = {t}.id JOIN {v} ON {v}.p = m",
        f"SELECT {u}.x AS m, {v}.q AS z FROM {t} LEFT JOIN {u} ON {u}.id = {t}.id LEFT JOIN {v} ON {v}.p = m WHERE z IS NOT NULL OR m IS NULL",
        f"SELECT {v}.p AS z FROM {t} LEFT JOIN {u} ON {u}.x = z JOIN {v} ON {v}.id = {t}.id",
        f"SELECT {t}.a AS k, {u}.x AS m FROM {t}, {u} WHERE k = m",
        f"SELECT {t}.a AS k, {u}.x AS m FROM {t} CROSS JOIN {u} WHERE k < m AND m < {n() + 2}",
        f"SELECT {t}.id AS i, {u}.y FROM {t} JOIN {u} ON {u}.id = i",
        f"SELECT {t}.id AS i, {u}.y FROM {t} LEFT JOIN {u} ON {u}.id = i + 1 WHERE i > {n()}",
        f"SELECT count(*) AS n FROM {t} JOIN {u} ON n > 0",
        f"SELECT count(*) AS n FROM {t} LEFT JOIN {u} ON {u}.id = {t}.id AND n > 0",
        f"SELECT {t}.a AS a FROM {t} JOIN {u} ON {u}.a = a",
        f"SELECT {t}.a AS k FROM {t} JOIN {u} ON {u}.a = k AND {u}.x > k",
        f"SELECT {u}.a AS k, count(*) AS n FROM {t} JOIN {u} ON {u}.id = {t}.id WHERE k > 0 GROUP BY k ORDER BY k",
    ]))


def f_write(s):
    t, u, v, c = s.t, s.u, s.v, s.c
    kind = rng.randint(0, 6)
    if kind == 0:
        s.add(f"UPDATE {t} SET a = a + 1 WHERE id IN (SELECT id * 1 AS i FROM {u} WHERE i > {n()}) RETURNING id, a")
    elif kind == 1:
        s.add(f"DELETE FROM {v} WHERE p IN (SELECT x + 0 AS k FROM {u} WHERE k > {n()}) RETURNING *")
    elif kind == 2:
        s.add(f"UPDATE {t} SET b = (SELECT y || '' AS w FROM {u} WHERE w IS NOT NULL AND {u}.id >= {t}.id ORDER BY {u}.id LIMIT 1) WHERE id > {n() + 2} RETURNING id, b")
    elif kind == 3:
        s.add(f"INSERT INTO {v} (p, q) SELECT a + 100 AS k, b FROM {t} WHERE k > 10{n()} ORDER BY id RETURNING *")
    elif kind == 4:
        s.add(f"UPDATE {t} SET c = q.k FROM (SELECT id AS i, x * 2 AS k FROM {u} WHERE k > 2) AS q WHERE {t}.id = q.i RETURNING {t}.id, c")
    elif kind == 5:
        s.add(f"CREATE TABLE {c} AS SELECT a * 5 AS f, b AS g FROM {t} WHERE f > {n()} OR g = 'a'")
        s.add(f"SELECT rowid, * FROM {c} ORDER BY rowid", ordered=True)
        s.add(f"DROP TABLE {c}")
    else:
        s.add(rng.choice([
            f"UPDATE {t} SET a = a WHERE k > 0",
            f"DELETE FROM {t} WHERE k > 0",
            f"UPDATE {t} SET a = 1 WHERE id = 1 RETURNING a AS k",
            f"DELETE FROM {v} WHERE EXISTS (SELECT x * 1 AS d FROM {u} WHERE d = {v}.p AND d > 3)",
            f"INSERT INTO {v} (p, q) SELECT x AS k, y FROM {u} WHERE k = (SELECT max(x) FROM {u}) RETURNING p",
        ]))


def f_random(s):
    t = s.t
    s.add(rng.choice([
        f"SELECT random() AS r FROM {t} WHERE r = r",
        f"SELECT count(*) FROM (SELECT random() AS r FROM {t} WHERE r <> r)",
        f"SELECT abs(random()) % 1 AS r FROM {t} WHERE r = r",
        f"SELECT (SELECT random()) AS r FROM {t} WHERE r = r",
        f"SELECT count(*) FROM {t} WHERE (SELECT random() AS r WHERE r = r) IS NULL",
        f"SELECT id FROM {t} WHERE EXISTS (SELECT random() AS r WHERE r <> r)",
    ]))


def f_dup(s):
    t = s.t
    s.add(rng.choice([
        f"SELECT a AS k, b AS k FROM {t} WHERE k > 1",
        f"SELECT a AS k, a * 10 AS k FROM {t} WHERE k > 2",
        f"SELECT a AS k, a * 10 AS k FROM {t} GROUP BY k HAVING k > 1 ORDER BY 1",
        f"SELECT a AS k, -a AS k FROM {t} ORDER BY k, id",
        f"SELECT a % 2 AS k, b AS k, count(*) FROM {t} GROUP BY k ORDER BY 1",
        f"SELECT a AS k, -a AS K FROM {t} WHERE K > 0 ORDER BY id",
    ]))


def f_param(s):
    t = s.t
    kind = rng.randint(0, 2)
    if kind == 0:
        s.add(f"SELECT a + 1 AS k FROM {t} WHERE k > ?", [n()])
    elif kind == 1:
        s.add(f"SELECT b AS k FROM {t} WHERE k = ?1 OR k = ?2", [rng.choice(TEXTS), rng.choice(TEXTS)])
    else:
        s.add(f"SELECT id AS i FROM {t} WHERE i = ? OR i IS ?", [n(), None])


def f_index(s):
    t = s.t
    s.add(rng.choice([
        f"SELECT id, a AS k FROM {t} WHERE k = {n()}",
        f"SELECT id, a AS k FROM {t} WHERE k IN (1, 2, NULL)",
        f"SELECT id AS i FROM {t} WHERE i BETWEEN 2 AND 4",
        f"SELECT id AS i FROM {t} WHERE i = {n()}",
        f"SELECT id AS i FROM {t} WHERE i > {n()} AND i < 6",
        f"SELECT id AS i, a AS k FROM {t} WHERE k = i",
        f"SELECT rowid AS r FROM {t} WHERE r IN (1, 3)",
        f"SELECT a AS k FROM {t} WHERE k = '2'",
    ]))


def fixed(s):
    """Hand-picked statements, the same in every schema and drawn from no random numbers, so
    the random ones keep their order: GROUP BY and ORDER BY terms by number (a * counted as
    its columns, parentheses, COLLATE, unary + and -, numbers past 32 bits), ambiguous names in
    GROUP BY, HAVING and ORDER BY, aliases in a subquery's GROUP BY over an outer column,
    aggregates of aggregate aliases, and aggregates deep in CASE."""
    t, u, v = s.t, s.u, s.v
    for sql, ordered in [
        (f"SELECT * FROM {t} GROUP BY 1", False),
        (f"SELECT *, count(*) FROM {t} GROUP BY 2", False),
        (f"SELECT *, count(*) FROM {t} GROUP BY 4", False),
        (f"SELECT *, count(*) FROM {t} GROUP BY 5", False),
        (f"SELECT *, count(*) FROM {t} GROUP BY 6", False),
        (f"SELECT count(*), * FROM {t} GROUP BY 3", False),
        (f"SELECT {u}.*, {t}.b, count(*) FROM {t} JOIN {u} ON {u}.id = {t}.id GROUP BY 5", False),
        (f"SELECT a, count(*) FROM {t} GROUP BY 2", False),
        (f"SELECT count(*) AS n FROM {t} GROUP BY n", False),
        (f"SELECT b, count(*) FROM {t} GROUP BY +1", False),
        (f"SELECT b, count(*) FROM {t} GROUP BY (1)", False),
        (f"SELECT b, count(*) FROM {t} GROUP BY 1 COLLATE BINARY", False),
        (f"SELECT b, count(*) FROM {t} GROUP BY -1", False),
        (f"SELECT b, count(*) FROM {t} GROUP BY (3)", False),
        (f"SELECT count(*) FROM {t} GROUP BY 3000000000", False),
        (f"SELECT a, b FROM {t} ORDER BY +2, id", True),
        (f"SELECT a, b FROM {t} ORDER BY (2), id", True),
        (f"SELECT a, b FROM {t} ORDER BY ((2)) DESC, id", True),
        (f"SELECT a, b FROM {t} ORDER BY 2 COLLATE BINARY, id", True),
        (f"SELECT a, b FROM {t} ORDER BY - -2, id", True),
        (f"SELECT a, b FROM {t} ORDER BY +(2), id", True),
        (f"SELECT a, b FROM {t} ORDER BY -1", True),
        (f"SELECT a, b FROM {t} ORDER BY +3", True),
        (f"SELECT a, b FROM {t} ORDER BY (0)", True),
        (f"SELECT a, b, id FROM {t} ORDER BY 3000000000, id", True),
        (f"SELECT a, b, id FROM {t} ORDER BY 2.0, id", True),
        (f"SELECT a FROM {t} UNION SELECT x FROM {u} ORDER BY (1)", True),
        (f"SELECT a FROM {t} UNION SELECT x FROM {u} ORDER BY - -1 DESC", True),
        (f"SELECT a FROM {t} UNION SELECT x FROM {u} ORDER BY +2", True),
        (f"SELECT a FROM {t} UNION ALL SELECT x FROM {u} ORDER BY 1 COLLATE BINARY", True),
        (f"SELECT {t}.a + 1 AS a FROM {t} JOIN {u} ON {u}.id = {t}.id GROUP BY a", False),
        (f"SELECT {t}.a + 1 AS a FROM {t} JOIN {u} ON {u}.id = {t}.id ORDER BY a", False),
        (f"SELECT {t}.a + 1 AS a FROM {t} JOIN {u} ON {u}.id = {t}.id ORDER BY a + 0", False),
        (f"SELECT {t}.a AS a, count(*) FROM {t} JOIN {u} ON {u}.id = {t}.id GROUP BY 1 HAVING a > 0", False),
        (f"SELECT {t}.b AS b2, count(*) FROM {t} JOIN {u} ON {u}.id = {t}.id GROUP BY b2 HAVING a > 0", False),
        (f"SELECT {t}.id AS id FROM {t} JOIN {u} ON {u}.id = {t}.id GROUP BY id", False),
        (f"SELECT {t}.b AS id FROM {t} JOIN {u} ON {u}.id = {t}.id GROUP BY {t}.b ORDER BY id", False),
        (f"SELECT id, EXISTS (SELECT 5 AS x, p * x AS w FROM {v} GROUP BY w HAVING count(*) > 1) FROM {u} ORDER BY id", True),
        (f"SELECT id, (SELECT p * x AS w FROM {v} GROUP BY w ORDER BY w LIMIT 1) FROM {u} ORDER BY id", True),
        (f"SELECT id, (SELECT count(*) FROM (SELECT 7 AS x, p + x AS w FROM {v} GROUP BY w)) FROM {u} ORDER BY id", True),
        (f"SELECT count(*) AS k FROM {t} GROUP BY a HAVING sum(k) > 1", False),
        (f"SELECT count(*) AS Cn FROM {t} GROUP BY a ORDER BY sum(cn)", False),
        (f"SELECT count(*) AS k FROM {t} GROUP BY a HAVING max(abs(k)) > 1", False),
        (f"SELECT count(*) AS k FROM {t} GROUP BY a HAVING count(*) + sum(k) > 1", False),
        (f"SELECT count(*) AS c FROM {t} GROUP BY a HAVING sum(c) > 1", False),
        (f"SELECT max(a) AS m FROM {t} GROUP BY b ORDER BY min(m)", False),
        (f"SELECT count(*) AS k FROM {t} HAVING sum(k) > 1", False),
        (f"SELECT a + 1 AS k FROM {t} GROUP BY a HAVING sum(k) > 1", False),
        (f"SELECT a + 1 AS k, count(*) FROM {t} GROUP BY k HAVING sum(k) > 1", False),
        (f"SELECT CASE WHEN 1 THEN CASE 1 WHEN 1 THEN count(*) END END FROM {t}", False),
        (f"SELECT CASE count(*) WHEN 0 THEN 'none' ELSE 'some' END FROM {t}", False),
        (f"SELECT CASE WHEN 1 THEN abs((abs((abs(count(*)))))) END FROM {t}", False),
    ]:
        s.add(sql, ordered=ordered)


FORMS = [(f_basic, 22), (f_shadow, 6), (f_outer, 12), (f_agg, 14), (f_compound, 6), (f_with, 6),
         (f_join, 10), (f_write, 6), (f_random, 2), (f_dup, 3), (f_param, 3), (f_index, 4)]


def check_state(s):
    for name in (s.t, s.u, s.v):
        s.add(f"SELECT * FROM {name} ORDER BY id", ordered=True)


def main():
    os.makedirs(OUT, exist_ok=True)
    weights = [w for _, w in FORMS]
    corpus = []
    total = 0
    for i in range(SCHEMAS):
        s = Schema(i)
        s.setup()
        for _ in range(PER):
            rng.choices(FORMS, weights)[0][0](s)
        fixed(s)
        check_state(s)
        total += len(s.results)
        tables = [s.t, s.u, s.v, s.c]
        corpus.append({"schema": i, "tables": tables, "results": s.results})
        write_luau(OUT, i, "alias_gen.py", tables, s.stmts)
    errors = write_json(OUT, corpus)
    print(f"{SCHEMAS} schemas, {total} statements ({errors} errors in SQLite), SQLite {sqlite3.sqlite_version}")


main()
