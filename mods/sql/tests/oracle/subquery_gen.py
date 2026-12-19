"""SQLite oracle for sql's subqueries and RETURNING: scalar subqueries, EXISTS and NOT EXISTS,
IN (SELECT ...) and NOT IN with NULLs and affinity, subqueries in FROM (joined, nested, and
inside correlated subqueries), correlated subqueries in every clause, and RETURNING on
INSERT, upserts, UPDATE, and DELETE. Writes the same corpus format as gen.py.

usage: python -I subquery_gen.py <out dir> [schemas] [statements per schema] [seed]

Every ORDER BY a statement ends with is a total order, so ordered results compare in order;
the rest compare as multisets. A scalar subquery that can find more than one row orders
them totally first, as its first row is its value. RETURNING rows compare as multisets, as
SQLite doesn't promise their order.
"""
import os
import random
import sqlite3
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from corpus import lit, run, write_json, write_luau  # noqa: E402

assert sqlite3.sqlite_version_info >= (3, 35, 0), "RETURNING needs SQLite 3.35"

OUT = sys.argv[1]
SCHEMAS = int(sys.argv[2]) if len(sys.argv) > 2 else 6
PER = int(sys.argv[3]) if len(sys.argv) > 3 else 110
SEED = int(sys.argv[4]) if len(sys.argv) > 4 else 1
rng = random.Random(SEED)

INTS = [None, -2, -1, 0, 1, 2, 2, 3, 4, 5, 7, 9]
TEXTS = [None, "1", "2", "3", "2.5", " 4", "a", "B", "abc", "", "x y", "10"]
REALS = [None, -1.5, 0.0, 0.5, 1.0, 2.0, 2.5, 3.0, 4.25, 6.0]


class Schema:
    """Three tables: t (id, a INTEGER, b TEXT, c REAL), u (id, x INTEGER, y TEXT, z REAL),
    and w (k INTEGER, v TEXT) without a row id column, some with indexes."""

    def __init__(self, i):
        self.i = i
        self.t, self.u, self.w = f"t{i}", f"u{i}", f"w{i}"
        self.stmts = []
        self.next_k = 100

    def add(self, sql, params=None, ordered=False):
        self.stmts.append((sql, params, ordered))

    def setup(self):
        t, u, w = self.t, self.u, self.w
        self.add(f"CREATE TABLE {t} (id INTEGER PRIMARY KEY, a INTEGER, b TEXT, c REAL) STRICT")
        self.add(f"CREATE TABLE {u} (id INTEGER PRIMARY KEY, x INTEGER, y TEXT, z REAL) STRICT")
        uniq = "UNIQUE" if self.i % 2 == 0 else ""
        self.add(f"CREATE TABLE {w} (k INTEGER {uniq}, v TEXT) STRICT")
        if self.i % 3 != 2:
            self.add(f"CREATE INDEX {u}_x ON {u} (x)")
        if self.i % 3 == 1:
            self.add(f"CREATE INDEX {t}_b ON {t} (b)")
        for _ in range(rng.randint(12, 20)):
            self.add(f"INSERT INTO {t} (a, b, c) VALUES (?, ?, ?)", [rng.choice(INTS), rng.choice(TEXTS), rng.choice(REALS)])
        for _ in range(rng.randint(8, 16)):
            self.add(f"INSERT INTO {u} (x, y, z) VALUES (?, ?, ?)", [rng.choice(INTS), rng.choice(TEXTS), rng.choice(REALS)])
        ks = rng.sample(range(-2, 12), 8)
        for k in ks:
            self.add(f"INSERT INTO {w} (k, v) VALUES (?, ?)", [k if rng.random() > 0.1 else None, rng.choice(TEXTS)])


# --- pieces --------------------------------------------------------------------------------

# group_concat is left out: its order would follow each engine's scan order
AGGS = ["count(*)", "count({c})", "sum({c})", "max({c})", "min({c})", "total({c})", "avg({c})"]
OPS = ["=", "<", "<=", ">", ">=", "!=", "IS", "IS NOT"]


def tcol(s, alias=None):
    p = (alias or s.t) + "."
    return p + rng.choice(["a", "a", "b", "c", "id"])


def ucol(s, alias=None):
    p = (alias or s.u) + "."
    return p + rng.choice(["x", "x", "y", "z", "id"])


def ucond(s, alias=None):
    """A WHERE term over u alone."""
    c = ucol(s, alias)
    return rng.choice([
        f"{c} > {lit(rng.choice(INTS[1:]))}",
        f"{c} IS NOT NULL",
        f"{c} IS NULL",
        f"{c} = {lit(rng.choice(INTS[1:] + TEXTS[1:]))}",
        f"{c} BETWEEN 0 AND 4",
        f"{(alias or s.u)}.id % 2 = 0",
        "0",
        "1",
    ])


def corr(s, talias=None, ualias=None, grouped=False):
    """A term that ties a row of u to the outer row of t; grouped, to t.a only, the column a
    grouped query groups by (any other column of t would come from an arbitrary row)."""
    tc = (talias or s.t) + ".a" if grouped else tcol(s, talias)
    uc = ucol(s, ualias)
    return f"{uc} {rng.choice(['=', '=', '<', '>', 'IS'])} {tc}"


def agg(c):
    return rng.choice(AGGS).format(c=c)


def scalar_sub(s, correlated, talias=None, grouped=False):
    """A scalar subquery over u: an aggregate, or a first row in a total order."""
    ua = rng.choice([None, "su"])
    frm = f"{s.u} AS {ua}" if ua else s.u
    conds = []
    if correlated:
        conds.append(corr(s, talias, ua, grouped))
    if rng.random() < 0.5:
        conds.append(ucond(s, ua))
    where = (" WHERE " + " AND ".join(conds)) if conds else ""
    if rng.random() < 0.6:
        return f"(SELECT {agg(ucol(s, ua))} FROM {frm}{where})"
    c = ucol(s, ua)
    desc = rng.choice(["", " DESC"])
    off = rng.choice(["", "", " OFFSET 1", " OFFSET 3"])
    return f"(SELECT {c} FROM {frm}{where} ORDER BY {c}{desc}, {(ua or s.u)}.id LIMIT 1{off})"


def in_sub(s, correlated, talias=None):
    ua = rng.choice([None, "iu"])
    frm = f"{s.u} AS {ua}" if ua else s.u
    conds = []
    if correlated:
        conds.append(corr(s, talias, ua))
    if rng.random() < 0.6:
        conds.append(ucond(s, ua))
    where = (" WHERE " + " AND ".join(conds)) if conds else ""
    c = ucol(s, ua)
    tail = rng.choice(["", "", "", f" ORDER BY {c}, {(ua or s.u)}.id LIMIT 3", " LIMIT 0"])
    dist = rng.choice(["", "", "DISTINCT "])
    return f"(SELECT {dist}{c} FROM {frm}{where}{tail})"


def exists_sub(s, correlated, talias=None):
    ua = rng.choice([None, "eu"])
    frm = f"{s.u} AS {ua}" if ua else s.u
    conds = []
    if correlated:
        conds.append(corr(s, talias, ua))
    if rng.random() < 0.6:
        conds.append(ucond(s, ua))
    where = (" WHERE " + " AND ".join(conds)) if conds else ""
    what = rng.choice(["1", "*", ucol(s, ua), "count(*)"])
    return f"EXISTS (SELECT {what} FROM {frm}{where})"


def order_t(s, alias=None):
    p = (alias or s.t) + "."
    return f" ORDER BY {p}{rng.choice(['a', 'b', 'c'])}{rng.choice(['', ' DESC'])}, {p}id"


# --- statements ----------------------------------------------------------------------------

def q_scalar(s):
    t = s.t
    kind = rng.randint(0, 6)
    if kind == 0:
        sub = scalar_sub(s, True)
        s.add(f"SELECT id, {sub} FROM {t}")
    elif kind == 1:
        sub = scalar_sub(s, False)
        s.add(f"SELECT id, a FROM {t} WHERE {tcol(s)} {rng.choice(OPS)} {sub}")
    elif kind == 2:
        sub = scalar_sub(s, True)
        s.add(f"SELECT id, b FROM {t} WHERE {sub} {rng.choice(OPS)} {tcol(s)}{order_t(s)}", ordered=True)
    elif kind == 3:
        sub = scalar_sub(s, True)
        s.add(f"SELECT id, {sub} AS v FROM {t} ORDER BY v, id", ordered=True)
    elif kind == 4:
        sub = scalar_sub(s, False)
        s.add(f"SELECT {sub}, {sub} + 1, typeof({sub})")
    elif kind == 5:
        inner = scalar_sub(s, True, "o")
        s.add(f"SELECT o.id, (SELECT {inner} + coalesce(o.a, 0)) FROM {t} AS o")
    else:
        sub = scalar_sub(s, True, grouped=True)
        s.add(f"SELECT a, count(*), {sub} FROM {t} GROUP BY a")


def q_exists(s):
    t = s.t
    kind = rng.randint(0, 3)
    neg = rng.choice(["", "NOT "])
    if kind == 0:
        s.add(f"SELECT id FROM {t} WHERE {neg}{exists_sub(s, True)}")
    elif kind == 1:
        s.add(f"SELECT id, {exists_sub(s, True)}, NOT {exists_sub(s, True)} FROM {t}")
    elif kind == 2:
        s.add(f"SELECT {exists_sub(s, False)}, {neg}{exists_sub(s, False)}")
    else:
        s.add(f"SELECT count(*) FROM {t} WHERE {neg}{exists_sub(s, True)} OR {tcol(s)} IS NULL")


def q_in(s):
    t = s.t
    kind = rng.randint(0, 5)
    neg = rng.choice(["", "NOT "])
    if kind == 0:
        s.add(f"SELECT id FROM {t} WHERE {tcol(s)} {neg}IN {in_sub(s, False)}")
    elif kind == 1:
        s.add(f"SELECT id, {tcol(s)} IN {in_sub(s, False)}, {tcol(s)} NOT IN {in_sub(s, False)} FROM {t}")
    elif kind == 2:
        s.add(f"SELECT id FROM {t} WHERE {tcol(s)} {neg}IN {in_sub(s, True)}")
    elif kind == 3:
        v = lit(rng.choice(INTS + TEXTS + REALS))
        s.add(f"SELECT {v} IN {in_sub(s, False)}, {v} NOT IN {in_sub(s, False)}")
    elif kind == 4:
        s.add(f"SELECT id, a + 0 {neg}IN {in_sub(s, False)}, b || '' IN {in_sub(s, False)} FROM {t}")
    else:
        s.add(f"SELECT id FROM {t} WHERE {tcol(s)} {neg}IN (SELECT k FROM {s.w}) AND b {neg}IN (SELECT v FROM {s.w})")


def derived(s):
    """A subquery for FROM and the names of its columns."""
    kind = rng.randint(0, 4)
    u = s.u
    if kind == 0:
        return f"(SELECT x, count(*) AS n, sum(z) AS sz FROM {u} GROUP BY x)", ["x", "n", "sz"]
    if kind == 1:
        return f"(SELECT id AS uid, y, x * 2 AS x2 FROM {u} WHERE {ucond(s)})", ["uid", "y", "x2"]
    if kind == 2:
        return f"(SELECT DISTINCT y FROM {u})", ["y"]
    if kind == 3:
        c = rng.choice(["x", "z", "y"])
        return f"(SELECT id AS uid, {c} AS m FROM {u} ORDER BY {c} DESC, id LIMIT 4)", ["uid", "m"]
    return f"(SELECT k, v, CAST(v AS INTEGER) AS vi FROM {s.w})", ["k", "v", "vi"]


def q_from(s):
    t = s.t
    kind = rng.randint(0, 7)
    d, cols = derived(s)
    if kind == 0:
        s.add(f"SELECT * FROM {d} AS d")
    elif kind == 1:
        c = rng.choice(cols)
        s.add(f"SELECT {t}.id, d.* FROM {t} JOIN {d} AS d ON d.{c} = {t}.{rng.choice(['a', 'b', 'c'])}")
    elif kind == 2:
        c = rng.choice(cols)
        s.add(f"SELECT {t}.id, d.{c} FROM {t} LEFT JOIN {d} AS d ON d.{c} = {t}.a")
    elif kind == 3:
        c = rng.choice(cols)
        s.add(f"SELECT count(*), max({c}), min({c}) FROM {d}")
    elif kind == 4:
        c = rng.choice(cols)
        v = lit(rng.choice(INTS[1:] + TEXTS[1:]))
        s.add(f"SELECT * FROM {d} AS d WHERE {c} = {v}")
    elif kind == 5:
        s.add(f"SELECT * FROM (SELECT * FROM {d} AS e) AS f, (SELECT count(*) AS c FROM {t}) AS g")
    elif kind == 6:
        s.add(f"SELECT id, (SELECT count(*) FROM (SELECT x FROM {s.u} WHERE x {rng.choice(['<', '>', '='])} {t}.a)) FROM {t}")
    else:
        s.add(f"SELECT * FROM (SELECT a, a, a + 1, b AS a FROM {t})")


def q_clauses(s):
    """Subqueries in other places: HAVING, ORDER BY, CASE, function arguments, LIMIT, ON."""
    t, u = s.t, s.u
    kind = rng.randint(0, 5)
    if kind == 0:
        s.add(f"SELECT a, count(*) FROM {t} GROUP BY a HAVING count(*) {rng.choice(['<', '>=', '='])} (SELECT count(*) FROM {u} WHERE {u}.x = {t}.a)")
    elif kind == 1:
        s.add(f"SELECT id FROM {t} ORDER BY (SELECT count(*) FROM {u} WHERE {corr(s)}), id", ordered=True)
    elif kind == 2:
        s.add(f"SELECT id, CASE WHEN {exists_sub(s, True)} THEN {scalar_sub(s, True)} ELSE 'none' END FROM {t}")
    elif kind == 3:
        s.add(f"SELECT id, coalesce({scalar_sub(s, True)}, -1), sum((SELECT count(*) FROM {u} WHERE {u}.x = {t}.a)) FROM {t} GROUP BY id")
    elif kind == 4:
        s.add(f"SELECT id FROM {t} ORDER BY id LIMIT (SELECT count(*) FROM {u} WHERE {ucond(s)})", ordered=True)
    else:
        s.add(f"SELECT {t}.id, {u}.id FROM {t} JOIN {u} ON {u}.x = {t}.a AND {u}.y IN (SELECT v FROM {s.w}) ORDER BY {t}.id, {u}.id", ordered=True)


def q_errors(s):
    t, u = s.t, s.u
    s.add(rng.choice([
        f"SELECT (SELECT x, y FROM {u})",
        f"SELECT id FROM {t} WHERE a IN (SELECT x, y FROM {u})",
        f"SELECT (SELECT nope FROM {u})",
        f"SELECT id FROM {t} WHERE EXISTS (SELECT 1 FROM {u} WHERE {u}.x = missing.a)",
        f"SELECT * FROM {t} JOIN (SELECT * FROM {u} WHERE {u}.x = {t}.a) AS d ON 1",
        f"SELECT rowid FROM (SELECT x FROM {u})",
        f"SELECT * FROM (SELECT x FROM {u}), (SELECT x FROM {u}) WHERE x > 0",
        f"SELECT a AS q, (SELECT q) FROM {t}",
    ]))


def returning(s, table):
    """A RETURNING clause. SQLite reads a REAL column inside a RETURNING expression in its stored
    form (an INTEGER for a whole value), and a comparison in a RETURNING subquery converts
    the column it reads in place, so expressions take only the columns that neither touches."""
    cols = {s.t: ["id", "a", "b", "c"], s.u: ["id", "x", "y", "z"], s.w: ["k", "v"]}[table]
    plain = {s.t: ["id", "a", "b"], s.u: ["id", "x", "y"], s.w: ["k", "v"]}[table]
    ints = {s.t: ["id", "a"], s.u: ["id", "x"], s.w: ["k"]}[table]
    picks = []
    for _ in range(rng.randint(1, 3)):
        r = rng.random()
        if r < 0.25:
            picks.append("*")
        elif r < 0.45:
            picks.append(rng.choice(cols))
        elif r < 0.6:
            picks.append(f"{rng.choice(cols)} AS r{len(picks)}")
        elif r < 0.7:
            picks.append(rng.choice(["rowid", "ROWID", "oid"]))
        elif r < 0.8:
            picks.append(f"{table}.{rng.choice(cols)}")
        elif r < 0.9:
            c = rng.choice(plain)
            picks.append(rng.choice([f"{c} || '!'", f"coalesce({c}, 'none') AS cz", f"typeof({c})", f"{c} IS NULL"]))
        else:
            c = rng.choice(ints)
            picks.append(f"(SELECT count(*) FROM {s.u} WHERE {s.u}.x = {table}.{c})")
    return " RETURNING " + ", ".join(picks)


def m_returning(s):
    t, u, w = s.t, s.u, s.w
    kind = rng.randint(0, 9)
    if kind == 0:
        rows = ", ".join(f"({lit(rng.choice(INTS))}, {lit(rng.choice(TEXTS))}, {lit(rng.choice(REALS))})" for _ in range(rng.randint(1, 3)))
        s.add(f"INSERT INTO {t} (a, b, c) VALUES {rows}{returning(s, t)}")
    elif kind == 1:
        s.next_k += 1
        k = rng.choice([s.next_k, rng.randint(-2, 12)])
        s.add(f"INSERT OR IGNORE INTO {w} (k, v) VALUES ({k}, {lit(rng.choice(TEXTS))}), ({rng.randint(-2, 12)}, 'q'){returning(s, w)}")
    elif kind == 2:
        if s.i % 2 == 0:
            k = rng.randint(-2, 12)
            act = rng.choice([
                "DO NOTHING",
                "DO UPDATE SET v = excluded.v || coalesce(v, '')",
                "DO UPDATE SET v = 'w' WHERE excluded.v > v",
            ])
            s.add(f"INSERT INTO {w} (k, v) VALUES ({k}, {lit(rng.choice(TEXTS))}) ON CONFLICT (k) {act}{returning(s, w)}")
        else:
            s.add(f"INSERT INTO {w} (k, v) VALUES ({rng.randint(-2, 12)}, 'p'){returning(s, w)}")
    elif kind == 3:
        rid = rng.randint(1, 20)
        s.add(f"INSERT OR REPLACE INTO {t} (id, a, b) VALUES ({rid}, {lit(rng.choice(INTS))}, 'r'){returning(s, t)}")
    elif kind == 4:
        s.add(f"UPDATE {t} SET a = coalesce(a, 0) + 1, b = b || 'u' WHERE {tcol(s)} {rng.choice(['>', '<', '=', 'IS'])} {lit(rng.choice(INTS))}{returning(s, t)}")
    elif kind == 5:
        s.add(f"UPDATE {u} SET z = (SELECT count(*) FROM {t} WHERE {t}.a = {u}.x) WHERE {ucond(s)}{returning(s, u)}")
    elif kind == 6:
        s.add(f"DELETE FROM {u} WHERE {ucond(s)}{returning(s, u)}")
    elif kind == 7:
        s.add(f"DELETE FROM {t} WHERE id IN (SELECT id FROM {t} WHERE {tcol(s)} IS NOT NULL ORDER BY {tcol(s)}, id LIMIT 2){returning(s, t)}")
    elif kind == 8:
        s.add(f"UPDATE {t} SET id = id + 1000 WHERE id = (SELECT max(id) FROM {t}){returning(s, t)}")
    else:
        s.add(f"INSERT INTO {t} DEFAULT VALUES{returning(s, t)}")


def m_subquery(s):
    """Changes whose WHERE, SET or VALUES have subqueries, some over the changed table."""
    t, u = s.t, s.u
    kind = rng.randint(0, 6)
    ret = returning(s, t) if rng.random() < 0.4 else ""
    if kind == 0:
        s.add(f"UPDATE {t} SET c = (SELECT total(z) FROM {u} WHERE {corr(s)}){ret}")
    elif kind == 1:
        s.add(f"UPDATE {t} SET a = (SELECT max(a) FROM {t}) + 1 WHERE id = (SELECT min(id) FROM {t}){ret}")
    elif kind == 2:
        s.add(f"UPDATE {t} SET a = (SELECT count(*) FROM {t} AS v WHERE v.a < {t}.a) WHERE b {rng.choice(['IN', 'NOT IN'])} (SELECT y FROM {u}){ret}")
    elif kind == 3:
        s.add(f"UPDATE {t} SET c = coalesce((SELECT sum(v.c) FROM {t} AS v WHERE v.id < {t}.id), 0){ret}")
    elif kind == 4:
        s.add(f"DELETE FROM {t} WHERE {rng.choice(['', 'NOT '])}EXISTS (SELECT 1 FROM {u} WHERE {u}.x = {t}.a) AND id % 3 = {rng.randint(0, 2)}{ret}")
    elif kind == 5:
        s.add(f"DELETE FROM {t} WHERE a > (SELECT avg(v.a) FROM {t} AS v WHERE v.b IS {t}.b){ret}")
    else:
        s.add(f"INSERT INTO {t} (a, b) VALUES ((SELECT max(a) FROM {t}) + 1, (SELECT min(y) FROM {u})), ((SELECT count(*) FROM {t}), 'n'){ret}")


def r_errors(s):
    t, w = s.t, s.w
    s.add(rng.choice([
        f"INSERT INTO {t} (a) VALUES (1) RETURNING {t}.*",
        f"INSERT INTO {t} (a) VALUES (1) RETURNING count(*)",
        f"INSERT INTO {t} AS z (a) VALUES (1) RETURNING z.a",
        f"UPDATE {t} AS z SET a = 1 WHERE id = 1 RETURNING z.a",
        f"DELETE FROM {t} WHERE id = 2 RETURNING nope",
        f"INSERT INTO {w} (k, v) VALUES (1, 'x') RETURNING excluded.k",
        f"INSERT INTO {t} (a) VALUES (1) RETURNING",
        f"UPDATE {t} SET a = 1 RETURNING abs(-9223372036854775807 - 1)",
    ]))


FORMS = [(q_scalar, 18), (q_exists, 10), (q_in, 16), (q_from, 14), (q_clauses, 8), (q_errors, 4), (m_returning, 16), (m_subquery, 9), (r_errors, 3)]


def check_state(s):
    s.add(f"SELECT * FROM {s.t} ORDER BY id", ordered=True)
    s.add(f"SELECT * FROM {s.u} ORDER BY id", ordered=True)
    s.add(f"SELECT rowid, * FROM {s.w} ORDER BY rowid", ordered=True)


def fixed(s):
    """Hand-picked forms the random ones don't reach: subqueries in ON, GROUP BY, CASE and
    function arguments, parameters inside subqueries, three levels of correlation, column
    names of subqueries in FROM, and RETURNING with parameters and on every row."""
    t, u, w = s.t, s.u, s.w
    for sql, params, ordered in [
        (f"SELECT {t}.id, {u}.id FROM {t} JOIN {u} ON {u}.x = (SELECT max(v.x) FROM {u} AS v WHERE v.x <= {t}.a) ORDER BY 1, 2", None, True),
        (f"SELECT (SELECT count(*) FROM {u} WHERE {u}.x = {t}.a) AS n, count(*) FROM {t} GROUP BY n ORDER BY n", None, True),
        (f"SELECT DISTINCT (SELECT count(*) FROM {u} WHERE {u}.x = {t}.a) FROM {t}", None, False),
        (f"SELECT id, CASE (SELECT count(*) FROM {u} WHERE {u}.x = {t}.a) WHEN 0 THEN 'none' WHEN 1 THEN 'one' ELSE 'many' END FROM {t}", None, False),
        (f"SELECT id, length((SELECT y FROM {u} WHERE {u}.id = {t}.id)), coalesce((SELECT z FROM {u} WHERE {u}.id = {t}.id), -1) FROM {t}", None, False),
        (f"SELECT CAST((SELECT '5') AS INTEGER) + 1, (SELECT 2) * (SELECT 3), -(SELECT 4), NOT (SELECT 0)", None, False),
        (f"SELECT id FROM {t} WHERE a IN (SELECT x FROM {u} WHERE x > ?) ORDER BY id", [2], True),
        (f"SELECT ?1, (SELECT ?1 + 1), (SELECT count(*) FROM {u} WHERE x = ?1)", [3], False),
        (f"SELECT id FROM {t} WHERE EXISTS (SELECT 1 FROM {u} WHERE {u}.x = {t}.a LIMIT 0)", None, False),
        (f"SELECT id FROM {t} WHERE EXISTS (SELECT 1 FROM {u} WHERE {u}.x = {t}.a LIMIT 1 OFFSET 50)", None, False),
        (f"SELECT (SELECT x FROM {u} ORDER BY x DESC NULLS FIRST, id LIMIT 1), (SELECT x FROM {u} ORDER BY x NULLS LAST, id LIMIT 1 OFFSET 99)", None, False),
        (f"SELECT b FROM {t} WHERE b = (SELECT x FROM {u} WHERE x IS NOT NULL ORDER BY x, id LIMIT 1)", None, False),
        (f"SELECT o.id, (SELECT (SELECT count(*) FROM {u} WHERE {u}.x = o.a AND {u}.id > m.id) FROM {t} AS m WHERE m.id = o.id) FROM {t} AS o", None, False),
        (f"SELECT o.id, (SELECT count(*) FROM (SELECT x FROM {u} WHERE x > o.a) AS d WHERE d.x < (SELECT max(a) FROM {t})) FROM {t} AS o", None, False),
        (f"SELECT * FROM (SELECT * FROM {t} JOIN {u} ON {u}.x = {t}.a)", None, False),
        (f'SELECT "a:1", a FROM (SELECT a, a + 1 AS a FROM {t})', None, False),
        (f"SELECT * FROM (SELECT * FROM {t}) AS {t} WHERE {t}.a > 1", None, False),
        (f"SELECT d.a, e.a FROM (SELECT a FROM {t} WHERE id < 4) AS d, (SELECT a FROM {t} WHERE id < 4) AS e", None, False),
        (f"SELECT x FROM (SELECT b AS x FROM {t}) WHERE x > 2", None, False),
        (f"SELECT typeof(x), x FROM (SELECT CAST(a AS REAL) AS x FROM {t})", None, False),
        (f"SELECT x FROM (SELECT a AS x FROM {t}) WHERE x IN (SELECT b FROM {t})", None, False),
        (f"SELECT * FROM (SELECT a FROM {t} LIMIT 3 OFFSET 2)", None, False),
        (f"SELECT count(*), sum(n) FROM (SELECT a, count(*) AS n FROM {t} GROUP BY a HAVING count(*) > 1)", None, False),
        (f"SELECT {t}.id, d.n FROM {t} LEFT JOIN (SELECT x, count(*) AS n FROM {u} GROUP BY x) AS d ON d.x = {t}.a WHERE d.n IS NULL", None, False),
        (f"SELECT * FROM {t} WHERE id = (SELECT max(id) FROM {t})", None, False),
        (f"SELECT * FROM {u} JOIN {t} ON {t}.id = (SELECT min(v.id) FROM {t} AS v WHERE v.a = {u}.x)", None, False),
        (f"SELECT id FROM {t} ORDER BY (SELECT count(*) FROM {u} WHERE {u}.x < {t}.a) DESC, id LIMIT 3", None, True),
        (f"SELECT a FROM {t} GROUP BY a HAVING EXISTS (SELECT 1 FROM {u} WHERE {u}.x = {t}.a) ORDER BY a", None, True),
        (f"SELECT NULL IN (SELECT x FROM {u}), NULL IN (SELECT x FROM {u} WHERE 0), NULL NOT IN (SELECT x FROM {u} WHERE 0), 99 NOT IN (SELECT x FROM {u})", None, False),
        (f"SELECT 1 IN (SELECT 1.0), '1' IN (SELECT 1), 1 IN (SELECT '1'), '1' IN (SELECT x FROM {u}), 2.0 IN (SELECT x FROM {u})", None, False),
        ("SELECT " + "(SELECT " * 12 + "7" + ")" * 12, None, False),
        (f"SELECT * FROM " + f"(SELECT * FROM " * 6 + t + ")" * 6, None, False),
        (f"INSERT INTO {t} (a, b) VALUES (?, ?) RETURNING ? + a, b || ?, id", [5, "p", 10, "!"], False),
        (f"INSERT INTO {t} (a, b) VALUES ((SELECT max(a) FROM {t}) + 1, (SELECT group_concat(v) FROM (SELECT v FROM {w} ORDER BY k LIMIT 2))) RETURNING *", None, False),
        (f"UPDATE {t} SET a = (SELECT x FROM {u} WHERE {u}.id = {t}.id) WHERE EXISTS (SELECT 1 FROM {u} WHERE {u}.id = {t}.id) RETURNING *", None, False),
        (f"UPDATE {t} SET b = 'z' WHERE id IN (SELECT id FROM {t} ORDER BY id DESC LIMIT 2) RETURNING id, b, (SELECT count(*) FROM {t} WHERE b = 'z')", None, False),
        (f"REPLACE INTO {t} (id, a, b) VALUES (1, -5, 'rep'), (2, -6, 'rep') RETURNING *", None, False),
        (f"INSERT INTO {t} DEFAULT VALUES RETURNING id, a IS NULL, (SELECT count(*) FROM {t})", None, False),
        (f"DELETE FROM {t} WHERE a IS NULL RETURNING id, (SELECT count(*) FROM {t} WHERE a IS NULL)", None, False),
        (f"DELETE FROM {w} RETURNING k, v", None, False),
        (f"SELECT count(*) FROM {w}", None, False),
        (f"DELETE FROM {t} RETURNING *", None, False),
        (f"SELECT count(*), (SELECT count(*) FROM {t}) FROM {t}", None, False),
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
                if n % 40 == 39:
                    check_state(s)
        check_state(s)
        res = run(s.stmts)
        total += len(res)
        corpus.append({"schema": i, "tables": [s.t, s.u, s.w], "results": res})
        write_luau(OUT, i, "subquery_gen.py", [s.t, s.u, s.w], s.stmts)
    errors = write_json(OUT, corpus)
    print(f"{SCHEMAS + 1} schemas, {total} statements ({errors} errors in SQLite), SQLite {sqlite3.sqlite_version}")


main()
