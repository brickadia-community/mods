"""SQLite oracle for sql's WITH: plain WITH tables (column lists, several, one read by another,
one read twice, inside subqueries, correlated, nested, shadowing) and recursive ones (counters,
LIMIT and OFFSET, ORDER BY queues, graph walks over a table, correlated, parameters), WITH on
INSERT, UPDATE, and DELETE, and the errors. Writes the same corpus format as gen.py.

usage: python -I with_gen.py <out dir> [schemas] [statements per schema] [seed]

Every ORDER BY a statement ends with is a total order, so ordered results compare in order;
the rest compare as multisets. Recursive tables stay well under the row limit, and none
relies on a LIMIT outside its definition to stop.
"""
import os
import random
import sqlite3
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from corpus import check_state, lit, run, write_json, write_luau  # noqa: E402

OUT = sys.argv[1]
SCHEMAS = int(sys.argv[2]) if len(sys.argv) > 2 else 6
PER = int(sys.argv[3]) if len(sys.argv) > 3 else 40
SEED = int(sys.argv[4]) if len(sys.argv) > 4 else 1
rng = random.Random(SEED)

INTS = [None, -2, -1, 0, 1, 2, 2, 3, 4, 5, 7, 9]
TEXTS = [None, "1", "2", "3", "2.5", " 4", "a", "B", "abc", "", "x y", "10"]
REALS = [None, -1.5, 0.0, 0.5, 1.0, 2.0, 2.5, 3.0, 4.25, 6.0]


class Schema:
    """t (id, a INTEGER, b TEXT, c REAL), u (id, x INTEGER, y TEXT, z REAL), and g (p, q
    INTEGER), the edges of a graph over the numbers 1 to 12 with no cycles."""

    def __init__(self, i):
        self.i = i
        self.t, self.u, self.g = f"t{i}", f"u{i}", f"g{i}"
        self.stmts = []

    def add(self, sql, params=None, ordered=False):
        self.stmts.append((sql, params, ordered))

    def setup(self):
        t, u, g = self.t, self.u, self.g
        self.add(f"CREATE TABLE {t} (id INTEGER PRIMARY KEY, a INTEGER, b TEXT, c REAL) STRICT")
        self.add(f"CREATE TABLE {u} (id INTEGER PRIMARY KEY, x INTEGER, y TEXT, z REAL) STRICT")
        self.add(f"CREATE TABLE {g} (p INTEGER, q INTEGER) STRICT")
        if self.i % 2 == 0:
            self.add(f"CREATE INDEX {g}_p ON {g} (p)")
        for _ in range(rng.randint(10, 16)):
            self.add(f"INSERT INTO {t} (a, b, c) VALUES (?, ?, ?)", [rng.choice(INTS), rng.choice(TEXTS), rng.choice(REALS)])
        for _ in range(rng.randint(6, 12)):
            self.add(f"INSERT INTO {u} (x, y, z) VALUES (?, ?, ?)", [rng.choice(INTS), rng.choice(TEXTS), rng.choice(REALS)])
        # edges only go up, so every walk ends; some nodes have several children
        for p in range(1, 12):
            for q in rng.sample(range(p + 1, 13), min(rng.choice([0, 1, 1, 2]), 12 - p)):
                self.add(f"INSERT INTO {g} (p, q) VALUES (?, ?)", [p, q])


def tcond(s, alias=None):
    p = (alias or s.t) + "."
    return rng.choice([
        f"{p}a > {rng.choice([0, 1, 2, 3])}",
        f"{p}a IS NOT NULL",
        f"{p}b IS NULL",
        f"{p}id % 2 = 0",
        f"{p}c >= 1",
        f"{p}b = {lit(rng.choice(TEXTS[1:]))}",
        "1",
    ])


def order_by(cols, total_col):
    c = rng.choice(cols)
    return f" ORDER BY {c}{rng.choice(['', ' DESC'])}, {total_col}"


# --- plain WITH ------------------------------------------------------------------------------

def w_simple(s):
    t = s.t
    kind = rng.randint(0, 7)
    if kind == 0:
        s.add(f"WITH c AS (SELECT id, a, b FROM {t} WHERE {tcond(s)}) SELECT * FROM c")
    elif kind == 1:
        s.add(f"WITH c(k, v) AS (SELECT id, a * 2 FROM {t}) SELECT k, v FROM c WHERE v {rng.choice(['>', '<', '='])} {rng.choice([0, 2, 4])}{order_by(['v'], 'k')}", ordered=True)
    elif kind == 2:
        s.add(f"WITH c AS (SELECT a, count(*) AS n, sum(c) AS sc FROM {t} GROUP BY a) SELECT * FROM c ORDER BY a", ordered=True)
    elif kind == 3:
        s.add(f"WITH c AS (SELECT b FROM {t}) SELECT b, typeof(b) FROM c WHERE b {rng.choice(['=', '>', '<'])} {rng.choice([2, 3, 10])}")
    elif kind == 4:
        s.add(f"WITH c(v) AS (SELECT b FROM {t}) SELECT v FROM c WHERE v = {rng.choice([1, 2, 3, 10])}")
    elif kind == 5:
        s.add(f"WITH c AS (SELECT DISTINCT a FROM {t}) SELECT count(*), max(a), min(a) FROM c")
    elif kind == 6:
        s.add(f"WITH c AS (SELECT id, a FROM {t} ORDER BY a{rng.choice(['', ' DESC'])}, id LIMIT {rng.randint(0, 5)}) SELECT * FROM c")
    else:
        s.add(f"WITH c AS (SELECT 1 AS one, 'two' AS two, NULL AS three) SELECT *, typeof(three) FROM c")


def w_several(s):
    t, u = s.t, s.u
    kind = rng.randint(0, 6)
    if kind == 0:
        s.add(f"WITH a AS (SELECT id, a FROM {t} WHERE {tcond(s)}), b AS (SELECT id, a + 1 AS a1 FROM a) SELECT * FROM b")
    elif kind == 1:
        s.add(f"WITH a AS (SELECT x FROM {u}), b AS (SELECT a FROM {t}) SELECT count(*) FROM a JOIN b ON a.x = b.a")
    elif kind == 2:
        # one table read twice, and a table read by one defined before it
        s.add(f"WITH b AS (SELECT * FROM a WHERE v > 0), a(k, v) AS (SELECT id, a FROM {t}) SELECT b.k, a.v FROM a JOIN b ON a.k = b.k")
    elif kind == 3:
        s.add(f"WITH c AS (SELECT id, a FROM {t}) SELECT x.id, y.id FROM c AS x JOIN c AS y ON x.a = y.a AND x.id < y.id ORDER BY 1, 2", ordered=True)
    elif kind == 4:
        s.add(f"WITH c AS (SELECT a FROM {t} WHERE a IS NOT NULL) SELECT (SELECT count(*) FROM c), (SELECT max(a) FROM c), (SELECT sum(a) FROM c WHERE a > 1)")
    elif kind == 5:
        s.add(f"WITH a AS (SELECT 1 AS v), b AS (SELECT v + 1 AS v FROM a), c AS (SELECT v * 10 AS v FROM b), d AS (SELECT a.v, b.v, c.v FROM a, b, c) SELECT * FROM d")
    else:
        s.add(f"WITH c AS (SELECT x, count(*) AS n FROM {u} GROUP BY x) SELECT {t}.id, c.n FROM {t} LEFT JOIN c ON c.x = {t}.a")


def w_sub(s):
    """WITH tables read from subqueries, and WITH inside subqueries."""
    t, u = s.t, s.u
    kind = rng.randint(0, 8)
    neg = rng.choice(["", "NOT "])
    if kind == 0:
        s.add(f"WITH c AS (SELECT x FROM {u} WHERE x IS NOT NULL) SELECT id FROM {t} WHERE a {neg}IN (SELECT x FROM c)")
    elif kind == 1:
        s.add(f"WITH c AS (SELECT x, y FROM {u}) SELECT id, (SELECT count(*) FROM c WHERE c.x = {t}.a) FROM {t}")
    elif kind == 2:
        s.add(f"WITH c AS (SELECT x FROM {u}) SELECT id FROM {t} WHERE {neg}EXISTS (SELECT 1 FROM c WHERE c.x > {t}.a)")
    elif kind == 3:
        s.add(f"SELECT id, (WITH c AS (SELECT {t}.a + 1 AS v) SELECT v FROM c) FROM {t}")
    elif kind == 4:
        s.add(f"SELECT id, (WITH c AS (SELECT x FROM {u} WHERE x = {t}.a) SELECT count(*) FROM c) FROM {t}")
    elif kind == 5:
        s.add(f"SELECT * FROM (WITH c AS (SELECT a, b FROM {t} WHERE {tcond(s)}) SELECT * FROM c) AS d WHERE d.a IS NOT NULL")
    elif kind == 6:
        s.add(f"WITH c AS (SELECT a FROM {t}) SELECT * FROM (SELECT a FROM c WHERE a > 1) AS d")
    elif kind == 7:
        s.add(f"WITH c AS (SELECT x AS v FROM {u}) SELECT (SELECT count(*) FROM (WITH c AS (SELECT a AS v FROM {t}) SELECT v FROM c)), (SELECT count(*) FROM c)")
    else:
        s.add(f"WITH c AS (SELECT id, x FROM {u}) SELECT id, (SELECT (SELECT count(*) FROM c WHERE c.x = o.a) FROM {t} AS m WHERE m.id = o.id) FROM {t} AS o")


def w_change(s):
    """WITH on INSERT, UPDATE, and DELETE."""
    t, u = s.t, s.u
    kind = rng.randint(0, 5)
    ret = rng.choice(["", " RETURNING id, a", " RETURNING *"])
    if kind == 0:
        s.add(f"WITH c AS (SELECT max(a) AS m FROM {t}) INSERT INTO {t} (a, b) VALUES ((SELECT m FROM c), 'w'){ret}")
    elif kind == 1:
        s.add(f"WITH c AS (SELECT x FROM {u} WHERE x IS NOT NULL) UPDATE {t} SET a = coalesce(a, 0) + 1 WHERE a IN (SELECT x FROM c){ret}")
    elif kind == 2:
        s.add(f"WITH c AS (SELECT id FROM {t} WHERE {tcond(s)} ORDER BY id LIMIT 2) DELETE FROM {t} WHERE id IN (SELECT id FROM c){ret}")
    elif kind == 3:
        s.add(f"WITH c(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM c WHERE n < 3) UPDATE {u} SET z = (SELECT sum(n) FROM c) WHERE id % 3 = {rng.randint(0, 2)} RETURNING id, z")
    elif kind == 4:
        s.add(f"WITH {t} AS (SELECT 99 AS id) DELETE FROM {t} WHERE id = (SELECT id FROM {t}){ret}")
    else:
        s.add(f"WITH c AS (SELECT count(*) AS n FROM {u}) UPDATE {t} SET c = (SELECT n FROM c) WHERE id = (SELECT min(id) FROM {t}) RETURNING c, (SELECT n FROM c)")


# --- recursive ------------------------------------------------------------------------------

def r_count(s):
    kind = rng.randint(0, 6)
    n = rng.randint(1, 30)
    rec = rng.choice(["", "RECURSIVE "])
    if kind == 0:
        s.add(f"WITH {rec}c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c WHERE x < {n}) SELECT x FROM c")
    elif kind == 1:
        lim = rng.randint(0, 12)
        off = rng.choice(["", f" OFFSET {rng.randint(0, 5)}"])
        s.add(f"WITH {rec}c(x) AS (SELECT {rng.randint(-3, 3)} UNION ALL SELECT x + {rng.randint(1, 3)} FROM c LIMIT {lim}{off}) SELECT x FROM c")
    elif kind == 2:
        s.add(f"WITH {rec}c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c WHERE x < {n}) SELECT count(*), sum(x), max(x), total(x * 0.5) FROM c")
    elif kind == 3:
        s.add(f"WITH {rec}f(i, a, b) AS (SELECT 1, 0, 1 UNION ALL SELECT i + 1, b, a + b FROM f WHERE i < {rng.randint(1, 40)}) SELECT i, a FROM f ORDER BY i", ordered=True)
    elif kind == 4:
        s.add(f"WITH {rec}c(x, s) AS (SELECT 1, 'a' UNION ALL SELECT x + 1, s || substr('abcdefghijklmnopqrstuvwxyz', x % 26 + 1, 1) FROM c WHERE x < {n}) SELECT x, s, length(s) FROM c")
    elif kind == 5:
        s.add(f"WITH {rec}c(x) AS (SELECT 1 UNION ALL SELECT x * 2 FROM c WHERE x < {rng.choice([100, 1000, 1 << 40])}) SELECT x, typeof(x) FROM c ORDER BY x DESC", ordered=True)
    else:
        s.add(f"WITH {rec}c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c WHERE x < {n}) SELECT x % 3 AS m, count(*) FROM c GROUP BY m ORDER BY m", ordered=True)


def r_tables(s):
    """Recursive tables over the schema's tables: walks of g, rows of t, joins."""
    t, u, g = s.t, s.u, s.g
    kind = rng.randint(0, 8)
    start = rng.randint(1, 6)
    if kind == 0:
        s.add(f"WITH w(n, d) AS (SELECT {start}, 0 UNION ALL SELECT {g}.q, w.d + 1 FROM w JOIN {g} ON {g}.p = w.n) SELECT n, d FROM w")
    elif kind == 1:
        s.add(f"WITH w(n) AS (SELECT {start} UNION ALL SELECT q FROM {g}, w WHERE p = w.n) SELECT count(*), count(DISTINCT n), max(n) FROM w")
    elif kind == 2:
        o = rng.choice(["2 DESC", "2", "1", "1 DESC", "2 DESC, 1", "d DESC", "dd", "n DESC"])
        lim = rng.choice(["", f" LIMIT {rng.randint(1, 8)}"])
        s.add(f"WITH w(n, d) AS (SELECT {start}, 0 AS dd UNION ALL SELECT {g}.q, w.d + 1 AS d FROM w JOIN {g} ON {g}.p = w.n ORDER BY {o}{lim}) SELECT n, d FROM w", ordered=True)
    elif kind == 3:
        s.add(f"WITH w(n, path) AS (SELECT {start}, '{start}' UNION ALL SELECT {g}.q, w.path || '/' || {g}.q FROM w JOIN {g} ON {g}.p = w.n) SELECT path FROM w ORDER BY path", ordered=True)
    elif kind == 4:
        s.add(f"WITH w(n) AS (SELECT p FROM {g} WHERE p <= {start} UNION ALL SELECT q FROM w JOIN {g} ON {g}.p = w.n WHERE q < 10) SELECT n, count(*) FROM w GROUP BY n ORDER BY n", ordered=True)
    elif kind == 5:
        s.add(f"WITH w(k, v) AS (SELECT id, a FROM {t} WHERE a IS NOT NULL UNION ALL SELECT k, v - 1 FROM w WHERE v > 0) SELECT k, count(*) FROM w GROUP BY k ORDER BY k", ordered=True)
    elif kind == 6:
        s.add(f"SELECT id, a, (WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c WHERE x < {t}.a) SELECT count(*) FROM c) FROM {t}")
    elif kind == 7:
        s.add(f"SELECT {t}.id, (WITH w(n) AS (SELECT {t}.id UNION ALL SELECT q FROM w JOIN {g} ON {g}.p = w.n) SELECT count(*) FROM w) FROM {t} WHERE {t}.id <= 12")
    else:
        s.add(f"WITH w(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM w WHERE n < 12), e AS (SELECT p, count(*) AS k FROM {g} GROUP BY p) SELECT w.n, coalesce(e.k, 0) FROM w LEFT JOIN e ON e.p = w.n ORDER BY w.n", ordered=True)


def r_params(s):
    a, b = rng.randint(-5, 5), rng.randint(1, 4)
    kind = rng.randint(0, 2)
    if kind == 0:
        s.add("WITH c(x) AS (SELECT ? UNION ALL SELECT x + ? FROM c WHERE x < 20) SELECT x FROM c", [a, b])
    elif kind == 1:
        s.add("WITH c(x) AS (SELECT ?1 UNION ALL SELECT x + 1 FROM c LIMIT ?2) SELECT x FROM c", [a, rng.randint(0, 9)])
    else:
        s.add(f"WITH c(x) AS (SELECT {a} UNION ALL SELECT x + 1 FROM c WHERE x < {a + 6}) SELECT count(*) FROM c, {s.t} WHERE {s.t}.a = c.x + ?", [b - 2])


def w_errors(s):
    t, u = s.t, s.u
    s.add(rng.choice([
        "WITH a AS (SELECT * FROM a) SELECT * FROM a",
        "WITH a AS (SELECT * FROM b), b AS (SELECT * FROM a) SELECT * FROM a",
        "WITH a AS (SELECT 1), a AS (SELECT 2) SELECT * FROM a",
        "WITH a(x, y) AS (SELECT 1) SELECT * FROM a",
        "WITH a(x) AS (SELECT 1, 2) SELECT * FROM a",
        "WITH c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c, c AS d WHERE x < 3) SELECT * FROM c",
        "WITH c(x) AS (SELECT 1 UNION ALL SELECT count(*) FROM c WHERE x < 3) SELECT * FROM c",
        "WITH c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c WHERE x < 3 GROUP BY x) SELECT * FROM c",
        "WITH c(x) AS (SELECT 1 UNION ALL SELECT (SELECT max(x) FROM c) FROM c WHERE x < 3) SELECT * FROM c",
        "WITH c(x) AS (SELECT 1 ORDER BY 1 UNION ALL SELECT x + 1 FROM c WHERE x < 3) SELECT * FROM c",
        "WITH c(x) AS (SELECT 1 LIMIT 1 UNION ALL SELECT x + 1 FROM c WHERE x < 3) SELECT * FROM c",
        "WITH c(x, y) AS (SELECT 1, 2 UNION ALL SELECT x + 1 FROM c WHERE x < 3) SELECT * FROM c",
        "WITH c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c WHERE x < 3 ORDER BY 2) SELECT * FROM c",
        "WITH c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c WHERE x < 3 ORDER BY x) SELECT * FROM c",
        f"WITH c AS (SELECT a FROM {t}) SELECT nope FROM c",
        f"WITH c AS (SELECT a FROM {t}) SELECT rowid FROM c",
        f"WITH c AS (SELECT a FROM {t}) SELECT * FROM {u} WHERE c.a = 1",
        "WITH c AS (SELECT 1) CREATE TABLE z (a INTEGER)",
        "WITH c AS SELECT 1",
        "WITH c() AS (SELECT 1) SELECT 1",
        "WITH c AS (SELECT 1), SELECT 1",
        "WITH c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c WHERE x < 3) SELECT x FROM main.c",
        f"WITH c AS (SELECT * FROM nope) SELECT * FROM c",
    ]))


FORMS = [(w_simple, 12), (w_several, 10), (w_sub, 12), (w_change, 6), (r_count, 12), (r_tables, 14), (r_params, 3), (w_errors, 5)]


def fixed(s):
    """Hand-picked forms: shadowing, names, MATERIALIZED, column naming, the recursive table's
    queue order without ORDER BY, OFFSET past its rows, and WITH tables nobody reads."""
    t, u, g = s.t, s.u, s.g
    for sql, params, ordered in [
        (f"WITH {t} AS (SELECT 9 AS id) SELECT * FROM {t}", None, False),
        (f"WITH C AS (SELECT 1 AS z) SELECT * FROM c", None, False),
        (f"WITH c AS (SELECT 1 AS z) SELECT * FROM (WITH c AS (SELECT 2 AS z) SELECT * FROM c), c", None, False),
        (f"WITH c AS (SELECT a FROM {t}), d AS (WITH c AS (SELECT 5 AS a) SELECT * FROM c) SELECT * FROM d", None, False),
        (f"WITH c AS (SELECT 1 AS z) SELECT (WITH d AS (SELECT z + 1 AS y FROM c) SELECT y FROM d)", None, False),
        (f"WITH c(x) AS MATERIALIZED (SELECT 1), d(y) AS NOT MATERIALIZED (SELECT 2) SELECT * FROM c, d", None, False),
        (f"WITH a(x, x) AS (SELECT 1, 2) SELECT * FROM a", None, False),
        (f"WITH a AS (SELECT 1, 1, 'q' AS r) SELECT * FROM a", None, False),
        (f"WITH a AS (SELECT a, a + 1 AS a FROM {t}) SELECT * FROM a", None, False),
        (f"WITH c AS (SELECT 1) SELECT 2", None, False),
        (f"WITH c AS (SELECT * FROM nope) SELECT 2", None, False),
        (f"WITH c(x, d) AS (SELECT 1, 0 UNION ALL SELECT x * 2, d + 1 FROM c WHERE d < 4) SELECT * FROM c", None, True),
        (f"WITH w(n, d) AS (SELECT 1, 0 UNION ALL SELECT {g}.q, d + 1 FROM w JOIN {g} ON {g}.p = w.n) SELECT * FROM w", None, True),
        (f"WITH w(n, d) AS (SELECT 1, 0 UNION ALL SELECT {g}.q, d + 1 FROM w JOIN {g} ON {g}.p = w.n ORDER BY 2 DESC) SELECT * FROM w", None, True),
        (f"WITH w(n, d) AS (SELECT 1, 0 UNION ALL SELECT {g}.q, d + 1 FROM w JOIN {g} ON {g}.p = w.n ORDER BY d + 1) SELECT * FROM w", None, True),
        (f"WITH w(n, d) AS (SELECT 1, 0 UNION ALL SELECT {g}.q, d FROM w JOIN {g} ON {g}.p = w.n ORDER BY q DESC) SELECT * FROM w", None, True),
        (f"WITH w(n, d) AS (SELECT 1, 0 UNION ALL SELECT {g}.q, d FROM w JOIN {g} ON {g}.p = w.n ORDER BY {g}.q NULLS LAST) SELECT * FROM w", None, True),
        (f"WITH c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c WHERE x < 3 LIMIT 2 OFFSET 5) SELECT * FROM c", None, False),
        (f"WITH c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c LIMIT 3, 4) SELECT * FROM c", None, True),
        (f"WITH c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c WHERE x < 5 LIMIT -1 OFFSET -2) SELECT * FROM c", None, True),
        (f"WITH c(x) AS (SELECT a FROM {t} WHERE 0 UNION ALL SELECT x + 1 FROM c) SELECT * FROM c", None, False),
        (f"WITH c(x) AS (SELECT a FROM {t} UNION ALL SELECT x + 1 FROM c WHERE x < 3) SELECT * FROM c", None, False),
        (f"WITH c(x) AS (SELECT b FROM {t} UNION ALL SELECT x FROM c WHERE 0) SELECT x FROM c WHERE x = 2", None, False),
        (f"WITH c(x) AS (SELECT 1 UNION ALL SELECT b FROM c, {t} WHERE x = 1) SELECT x, typeof(x) FROM c WHERE x = 2", None, False),
        (f"WITH c(x) AS (SELECT 1 UNION ALL SELECT DISTINCT x + 1 FROM c, {t} WHERE x < 3) SELECT x FROM c", None, False),
        (f"WITH c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c LEFT JOIN {u} ON 0 WHERE x < 3) SELECT * FROM c", None, False),
        (f"WITH c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM {u} JOIN c ON 1 WHERE x < 3) SELECT x, count(*) FROM c GROUP BY x ORDER BY x", None, True),
        (f"WITH c(x) AS (SELECT 1 UNION ALL SELECT c.x + 1 FROM c WHERE c.x < 3) SELECT c.x FROM c", None, False),
        (f"WITH c(x) AS (SELECT 1 UNION ALL SELECT z.x + 1 FROM c AS z WHERE z.x < 3) SELECT x FROM c", None, False),
        (f"WITH c(x) AS (SELECT 1 UNION ALL SELECT c.x + 1 FROM c AS z WHERE z.x < 3) SELECT x FROM c", None, False),
        (f"WITH c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c WHERE x < 3) SELECT * FROM c AS a, c AS b", None, False),
        (f"WITH c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c WHERE x < 3) SELECT a.x, (SELECT count(*) FROM c WHERE c.x < a.x) FROM c AS a", None, False),
        (f"WITH c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c WHERE x < 5) SELECT x FROM c ORDER BY x DESC LIMIT 2", None, True),
        (f"WITH c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c WHERE x < 400) SELECT count(*), sum(x) FROM c", None, False),
        (f"WITH c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c WHERE x < 10) SELECT group_concat(x, '-') FROM c", None, False),
        (f"SELECT id, (WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c WHERE x < {t}.a + 1) SELECT group_concat(x) FROM c) FROM {t}", None, False),
        (f"SELECT id, (WITH RECURSIVE c(x) AS (SELECT {t}.a UNION ALL SELECT x + 1 FROM c WHERE x < 3) SELECT count(*) FROM c) FROM {t}", None, False),
        (f"WITH c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c WHERE x < 3) SELECT * FROM {t} WHERE a IN (SELECT x FROM c) ORDER BY id", None, True),
        (f"WITH c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c WHERE x < 3), d(y) AS (SELECT x * 2 FROM c) SELECT * FROM d", None, False),
        (f"WITH c(x, y) AS (SELECT 1, 'a' UNION ALL SELECT x + 1, y || 'b' FROM c WHERE x < 3) SELECT * FROM c", None, False),
        (f"WITH c AS (SELECT 1 AS x UNION ALL SELECT x + 1 FROM c WHERE x < 3) SELECT * FROM c", None, False),
        (f"WITH c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c WHERE x < (SELECT count(*) FROM {t})) SELECT max(x) FROM c", None, False),
        (f"WITH c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c WHERE EXISTS (SELECT 1 FROM {t} WHERE {t}.a = c.x)) SELECT x FROM c", None, False),
        (f"WITH c AS (SELECT 5 AS v) INSERT INTO {t} (a) VALUES ((SELECT v FROM c)) RETURNING a, (SELECT v FROM c)", None, False),
        (f"WITH c AS (SELECT 1 AS v) UPDATE {t} SET a = (SELECT v FROM c) WHERE id = 1 RETURNING *", None, False),
        (f"WITH c(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM c WHERE n < 4) DELETE FROM {u} WHERE id IN (SELECT n FROM c) RETURNING id", None, False),
        ("WITH c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c WHERE x < 3)", None, False),
        ("WITH c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c WHERE x < 3) SELECT * FROM c;", None, False),
    ]:
        s.add(sql, params, ordered)


def main():
    os.makedirs(OUT, exist_ok=True)
    weights = [w for _, w in FORMS]
    corpus = []
    total = 0
    for i in range(SCHEMAS + 1):
        s = Schema(i)
        s.setup()
        if i == SCHEMAS:
            fixed(s)
        else:
            for n in range(PER):
                rng.choices(FORMS, weights)[0][0](s)
                if n % 20 == 19:
                    check_state(s)
        check_state(s)
        res = run(s.stmts)
        total += len(res)
        corpus.append({"schema": i, "tables": [s.t, s.u, s.g], "results": res})
        write_luau(OUT, i, "with_gen.py", [s.t, s.u, s.g], s.stmts)
    errors = write_json(OUT, corpus)
    print(f"{SCHEMAS + 1} schemas, {total} statements ({errors} errors in SQLite), SQLite {sqlite3.sqlite_version}")


main()
