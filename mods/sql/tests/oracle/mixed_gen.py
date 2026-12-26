"""SQLite oracle for what sql compares and looks up by: columns of compound selects and
recursive WITH tables that give numbers and text, or REALs and integers, against columns,
literals, casts, lists, and subqueries; IS [NOT] TRUE and FALSE; rows looked up by a subquery or by random(), as the count
of the rows found; ORDER BY the row id or another column with LIMIT and OFFSET; and upserts
whose subqueries read excluded. Writes the same corpus format as gen.py.

usage: python -I mixed_gen.py <out dir> [schemas] [statements per schema] [seed]

t's row ids are 1 to its number of rows, so a random one of them always finds a row.
"""
import os
import random
import sqlite3
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from corpus import check_state, result, write_json, write_luau  # noqa: E402

OUT = sys.argv[1]
SCHEMAS = int(sys.argv[2]) if len(sys.argv) > 2 else 6
PER = int(sys.argv[3]) if len(sys.argv) > 3 else 150
SEED = int(sys.argv[4]) if len(sys.argv) > 4 else 1
rng = random.Random(SEED)

INTS = [None, -1, 0, 1, 2, 2, 5, 6, 10, 10, 50]
TEXTS = [None, "1", "2", "05", "5", "10", "10.0", "x", "", "6", "2x"]
REALS = [None, -1.5, 0.0, 0.25, 1.0, 2.0, 2.5, 5.0, 10.0]


class Schema:
    """t (id, a INTEGER, b TEXT, c REAL), with an index on a or b in some schemas, and
    u (id, x INTEGER UNIQUE, y TEXT, z REAL)."""

    def __init__(self, i):
        self.i = i
        self.t, self.u = f"mt{i}", f"mu{i}"
        self.con = sqlite3.connect(":memory:", isolation_level=None)
        self.stmts = []
        self.results = []

    def add(self, sql, params=None, ordered=False):
        r = result(self.con, sql, params, ordered, not sql.startswith(("CREATE", "DROP")))
        self.stmts.append((sql, params))
        self.results.append(r)
        return r

    def setup(self):
        t, u = self.t, self.u
        self.add(f"CREATE TABLE {t} (id INTEGER PRIMARY KEY, a INTEGER, b TEXT, c REAL) STRICT")
        self.add(f"CREATE TABLE {u} (id INTEGER PRIMARY KEY, x INTEGER UNIQUE, y TEXT, z REAL) STRICT")
        if self.i % 3 == 1:
            self.add(f"CREATE INDEX {t}_a ON {t} (a)")
        elif self.i % 3 == 2:
            self.add(f"CREATE INDEX {t}_b ON {t} (b)")
        self.rows = rng.randint(12, 20)
        for n in range(self.rows):
            self.add(f"INSERT INTO {t} VALUES (?, ?, ?, ?)", [n + 1, rng.choice(INTS), rng.choice(TEXTS), rng.choice(REALS)])
        for x in rng.sample(range(-1, 12), 7):
            self.add(f"INSERT INTO {u} (x, y, z) VALUES (?, ?, ?)", [x, rng.choice(TEXTS), rng.choice(REALS)])


def literal():
    return rng.choice(["5", "'5'", "10", "'10'", "2.0", "'x'", "1", "'1'", "'05'", "NULL", "CAST('5' AS TEXT)", "CAST('10' AS INTEGER)", "+5"])


def column(p):
    return p + rng.choice(["a", "b", "c", "id"])


TYPED = ["a", "b", "c", "c", "id", "CAST(a AS TEXT)", "CAST(b AS INTEGER)", "CAST(a AS REAL)", "(c)"]
UNTYPED = ["a + 1", "b || ''", "+b", "NULL", "'5'", "5", "2.5", "+c", "coalesce(a, b)", "CASE WHEN a > 2 THEN a ELSE b END"]


def one(s, p="", exprs=TYPED + UNTYPED):
    """A SELECT of one column whose affinity is of any kind."""
    return f"SELECT {rng.choice(exprs)}{p} FROM {s.t}" + rng.choice(["", f" WHERE id < {rng.randint(3, 9)}", " WHERE a IS NOT NULL"])


def mixed(s, name="v"):
    """A compound select of one column, named name, whose SELECTs give several types. Left out:
    a first SELECT of no affinity before others that have one, which SQLite's versions read in
    different ways."""
    op = rng.choice([" UNION ALL ", " UNION ALL ", " UNION "])
    first = rng.choice(TYPED + TYPED + UNTYPED)
    rest = UNTYPED if first in UNTYPED else TYPED + UNTYPED
    return one(s, f" AS {name}", [first]) + op + op.join(one(s, "", rest) for _ in range(rng.choice([1, 1, 2])))


def test(s, v, other):
    """A test of v, a value that can be of a mixed column, against other or things like it."""
    o = other()
    return rng.choice([
        f"{v} {rng.choice(['=', '<', '>', '<=', '>=', '<>'])} {o}",
        f"{o} {rng.choice(['=', '<', '>'])} {v}",
        f"{v} IS {rng.choice(['', 'NOT '])}{o}",
        f"{v} BETWEEN {o} AND {other()}",
        f"{o} BETWEEN {v} AND {other()}",
        f"{v} IN ({o}, {other()})",
        f"{o} IN ({v}, {other()})",
        f"{v} IN ({one(s)})",
        f"{o} IN ({mixed(s)})",
        f"{v} NOT IN (SELECT b FROM {s.t} WHERE b IS NOT NULL)",
        f"CASE {v} WHEN {o} THEN 1 WHEN {other()} THEN 2 ELSE 0 END",
        f"CASE {o} WHEN {v} THEN 1 ELSE 0 END",
    ])


def f_column(s):
    """A mixed column of a subquery in FROM or a WITH table, also through another subquery."""
    # without the LIMIT, SQLite may move a WHERE into the compound select, where each SELECT's own
    # column, not the compound's, decides what is converted
    q = f"{mixed(s)} LIMIT 1000"
    if rng.random() < 0.3:
        q = f"SELECT v FROM ({q})"
    if rng.random() < 0.5:
        head, src = f"WITH m(v) AS ({q}) ", "m"
    else:
        head, src = "", f"({q}) AS m"
    r = rng.random()
    if r < 0.4:
        s.add(f"{head}SELECT v, typeof(v), v / 2, {test(s, 'v', literal)}, {test(s, 'm.v', literal)} FROM {src}")
    elif r < 0.6:
        s.add(f"{head}SELECT v FROM {src} WHERE {test(s, 'v', literal)}")
    elif r < 0.85:
        s.add(f"{head}SELECT t.id, v, typeof(v) FROM {s.t} t JOIN {src} ON {test(s, 'm.v', lambda: column('t.'))}")
    else:
        s.add(f"{head}SELECT id FROM {s.t} t WHERE EXISTS (SELECT 1 FROM {src} WHERE {test(s, 'm.v', lambda: column('t.'))})")


def f_scalar(s):
    """A compound select as a value, alone, in a second one, and through a column or alias."""
    i = rng.randint(1, s.rows)
    one_of = rng.choice([("a", "b"), ("b", "a"), ("b", "c"), ("c", "b"), ("a", "c"), ("c", "a"), ("a", "a"), ("b", "b || ''")])
    parts = [f"SELECT {one_of[0]} FROM {s.t} WHERE id = {i}", f"SELECT {one_of[1]} FROM {s.t} WHERE id = 0"]
    rng.shuffle(parts)
    m = f"({' UNION ALL '.join(parts)})"
    r = rng.random()
    if r < 0.3:
        s.add(f"SELECT {', '.join(test(s, m, literal) for _ in range(2))}")
    elif r < 0.5:
        s.add(f"SELECT {', '.join(test(s, f'(SELECT {m})', literal) for _ in range(2))}")
    elif r < 0.75:
        s.add(f"SELECT x, typeof(x), x / 2, {', '.join(test(s, 'x', literal) for _ in range(3))} FROM (SELECT {m} AS x)")
    else:
        s.add(f"SELECT id, {m} AS x FROM {s.t} WHERE {test(s, 'x', lambda: column(''))}")


def f_recursive(s):
    """A recursive WITH table whose recursive SELECT gives other types than the first."""
    if rng.random() < 0.3:
        # two columns that read each other, also through a subquery
        x, y = rng.choice(["a", "b", "c", "id"]), rng.choice(["a", "b", "c", "id"])
        steps = ["x", "y", "(SELECT x)", "(SELECT y)", "((SELECT y))", "(SELECT (SELECT x))", "CAST(y AS TEXT)", "CAST(x AS INTEGER)", "x + 1", "y || ''", "d"]
        op = rng.choice([" UNION ALL ", " UNION "])
        s.add(f"WITH RECURSIVE r(d, x, y) AS (SELECT 0, {x}, {y} FROM {s.t} WHERE id = {rng.randint(1, s.rows)}{op}SELECT d + 1, {rng.choice(steps)}, {rng.choice(steps)} FROM r WHERE d < {rng.randint(1, 3)}) SELECT d, x, typeof(x), y, typeof(y), x = y, x < y, {test(s, 'x', literal)}, {test(s, 'y', literal)} FROM r")
        return
    first = rng.choice([f"b FROM {s.t} WHERE id = {rng.randint(1, s.rows)}", f"c FROM {s.t} WHERE id = {rng.randint(1, s.rows)}", f"a FROM {s.t} WHERE id = {rng.randint(1, s.rows)}", "'5'", "5", "CAST('5' AS TEXT)", "CAST(5 AS TEXT)", "2.5"])
    if " FROM" in first:
        e, rest = first.split(" FROM", 1)
        first = f"0, {e}{' AS q' if rng.random() < 0.2 else ''} FROM{rest}"
    else:
        first = f"0, {first}"
    steps = ["x + 1", "x || '1'", "x || ''", "CAST(x + 1 AS TEXT)", "CAST(x AS INTEGER)", "x", "-x", "d", "(SELECT x)", "(SELECT max(b) FROM %s)" % s.t, "coalesce(x, 1)"]
    recs = [f"SELECT d + 1, {rng.choice(steps)} FROM r WHERE d < {rng.randint(2, 4)}{rng.choice(['', ' AND x < 8', ' AND x <> 6', ' AND x IS NOT NULL'])}"]
    if rng.random() < 0.25:
        recs.append(f"SELECT d + 2, {rng.choice(steps)} FROM r WHERE d < 2")
    op = rng.choice([" UNION ALL ", " UNION "])
    w = f"WITH RECURSIVE r(d, x) AS (SELECT {first}{op}{op.join(recs)}) "
    if rng.random() < 0.7:
        s.add(w + f"SELECT d, x, typeof(x), {', '.join(test(s, 'x', literal) for _ in range(3))} FROM r")
    else:
        s.add(w + f"SELECT t.id, d, x FROM {s.t} t JOIN r ON {test(s, 'r.x', lambda: column('t.'))}")


def truth(p=""):
    v = rng.choice(["a", "b", "c", "a - 2", "a > 1", "b = '5'", "NULL", "a IS NULL", "2", "'x'", "0.25"])
    if v in ("a", "b", "c") or v.startswith("a "):
        v = p + v
    elif v.startswith("b "):
        v = p + v
    if " " in v:
        v = f"({v})"
    how = rng.choice(["IS", "IS NOT", "IS", "IS NOT", "IS DISTINCT FROM", "IS NOT DISTINCT FROM"])
    return f"{v} {how} {rng.choice(['TRUE', 'FALSE', 'TRUE', 'FALSE', '(TRUE)', '1', '0'])}"


def f_truth(s):
    t = s.t
    s.add(rng.choice([
        lambda: f"SELECT id, {truth()}, {truth()}, {truth()} FROM {t}",
        lambda: f"SELECT id FROM {t} WHERE {truth()} AND {truth()}",
        lambda: f"SELECT id FROM {t} WHERE NOT ({truth()} OR {truth()})",
        lambda: f"SELECT t.id, u.id FROM {t} t LEFT JOIN {s.u} u ON u.id = t.id AND {truth('t.')}",
        lambda: f"SELECT count(*), {truth()} AS w FROM {t} GROUP BY w",
        lambda: f"SELECT sum(CASE WHEN {truth()} THEN 1 ELSE 0 END), sum({truth()}) FROM {t}",
        lambda: f"UPDATE {t} SET c = c WHERE {truth()}",
    ])())


def f_latest(s):
    """ORDER BY with LIMIT: by the row id, which needs no sorting, and by other columns."""
    t = s.t
    limit = rng.choice(["", f" LIMIT {rng.randint(0, 6)}", f" LIMIT {rng.randint(1, 6)}", f" LIMIT {rng.randint(1, 5)} OFFSET {rng.randint(0, 25)}", " LIMIT -1 OFFSET 3"])
    where = rng.choice(["", "", " WHERE a > 1", " WHERE b IS NOT NULL", f" WHERE id > {rng.randint(1, 9)}", f" WHERE id BETWEEN 3 AND {rng.randint(3, 14)}", " WHERE a = 10", " WHERE b IN ('5', '10', 'x')", " WHERE id IN (9, 3, 5, 3)", f" WHERE id IN (SELECT id FROM {s.u})", " WHERE 0"])
    way = rng.choice(["", " ASC", " DESC", " DESC", " DESC NULLS LAST", " NULLS FIRST"])
    by, cols = rng.choice([("id", "id, a, b"), ("rowid", "b, id"), ("2", "a, id, c"), ("k", "a, id AS k"), ("m.id", "m.*"), ("(id)", "a + 1, b || 'x'"), ("_rowid_", "*"), ("id", "abs(a), a AS b")])
    r = rng.random()
    if r < 0.5:
        s.add(f"SELECT {cols} FROM {t} AS m{where} ORDER BY {by}{way}{rng.choice(['', ', a', ', c DESC'])}{limit}", ordered=True)
    elif r < 0.75:
        c = rng.choice(["a", "b", "c", "a % 3", "2", "length(b)"])
        s.add(f"SELECT id, {rng.choice(['a', 'b', 'c', 'a + 1'])} FROM {t}{where} ORDER BY {c}{way}, id{rng.choice(['', ' DESC'])}{limit}", ordered=True)
    elif r < 0.85:
        s.add(f"SELECT u.id, (SELECT a FROM {t} AS m WHERE m.id < u.x ORDER BY id{way} LIMIT 1) FROM {s.u} AS u")
    elif r < 0.93:
        s.add(f"SELECT count(*), sum(id) FROM (SELECT id FROM {t}{where} ORDER BY id{way}{limit})")
    else:
        s.add(f"SELECT DISTINCT a FROM {t}{where} ORDER BY a{way}{limit}", ordered=True)


def f_random(s):
    """One row found by a random row id, again and again: any other count is a bug."""
    t, n = s.t, s.rows
    pick = rng.choice([f"abs(random()) % {n} + 1", f"(SELECT abs(random()) % {n} + 1)", f"(SELECT 1 + abs(random()) % count(*) FROM {t})"])
    sql = rng.choice([
        f"SELECT count(*) FROM {t} WHERE id = {pick}",
        f"SELECT count(*) FROM {t} WHERE {pick} = id AND id > 0",
        f"SELECT count(*) FROM {t} WHERE id IN ({pick})",
        f"SELECT count(*) FROM (SELECT id FROM {t} WHERE id = {pick})",
        f"SELECT count(*) FROM {s.u} AS u JOIN {t} ON {t}.id = {pick} WHERE u.id = 1",
        f"SELECT count(*) FROM (SELECT id FROM {t} WHERE id >= {pick} ORDER BY id LIMIT 1)",
        f"SELECT count(*) FROM (SELECT id FROM {t} ORDER BY random() LIMIT 1)",
        f"UPDATE {t} SET a = a WHERE id = {pick}",
    ])
    r = s.add(sql)
    got = r["rows"][0][0] if r["ok"] and "rows" in r else "i%d" % r["changes"]
    if got != "i1":
        raise SystemExit(f"SQLite finds {got} rows, not one: {sql}")


def f_lookup(s):
    """Lookups by a subquery, one in another and in joins, and next to other terms."""
    t, u = s.t, s.u
    top = lambda: rng.choice([f"(SELECT max(id) FROM {t})", f"(SELECT min(x) FROM {u} WHERE x > 0)", f"(SELECT a FROM {t} WHERE id = {rng.randint(1, s.rows)})", f"(SELECT max(id) FROM {t} WHERE id <= (SELECT max(x) FROM {u}))", f"(SELECT b FROM {t} WHERE id = 3)"])
    s.add(rng.choice([
        lambda: f"SELECT id, a FROM {t} WHERE id = {top()}",
        lambda: f"SELECT id, a FROM {t} WHERE {rng.choice(['a', 'b'])} = {top()} AND id > 1",
        lambda: f"SELECT id FROM {t} WHERE id BETWEEN {top()} AND {top()}",
        lambda: f"SELECT id FROM {t} WHERE id > {top()} OR id = {top()}",
        lambda: f"SELECT id FROM {t} WHERE id >= {top()} AND id < {top()}",
        lambda: f"SELECT id FROM {t} WHERE {rng.choice(['id', 'a', 'b'])} IN ({top()}, {top()}, 2)",
        lambda: f"SELECT t.id, u.id FROM {t} t JOIN {u} u ON u.id = {top()} AND u.x = t.a",
        lambda: f"SELECT t.id, u.id FROM {t} t LEFT JOIN {u} u ON u.x = t.a + {rng.randint(0, 1)} AND u.id < {top()}",
        lambda: f"SELECT t.id, u.id FROM {t} t, {u} u WHERE u.id = t.id % 4 + 1 AND t.id = {top()}",
        lambda: f"SELECT id FROM {t} o WHERE id = (SELECT max(id) FROM {t} WHERE a = o.a)",
        lambda: f"UPDATE {t} SET c = c + 1 WHERE id = {top()}",
    ])())


def f_upsert(s):
    """DO UPDATE whose subqueries read the new row."""
    u = s.u
    x = rng.choice([-1, 0, 1, 2, 3, 5, 10, 11])
    sub = rng.choice([
        f"(SELECT max(id) FROM {s.t} WHERE id <= excluded.x)",
        f"(SELECT count(*) FROM {u} AS o WHERE o.x < excluded.x AND o.id <> {u}.id)",
        f"(SELECT excluded.x + {u}.x)",
        f"(SELECT sum(v) FROM (SELECT a AS v FROM {s.t}) WHERE v < (SELECT excluded.x))",
        f"(SELECT max(id) FROM {s.t} WHERE a = excluded.nope)",
        f"(SELECT id FROM {s.t} WHERE id = excluded.x)",
    ])
    where = rng.choice(["", "", f" WHERE EXISTS (SELECT 1 FROM {s.t} WHERE id = excluded.x)", " WHERE excluded.z IS NOT NULL"])
    s.add(f"INSERT INTO {u} (x, y, z) VALUES ({x}, '{rng.choice('pqr')}', {rng.choice(['1.5', '-2.0', 'NULL'])}), ({x + 1}, 'n', 0.5) ON CONFLICT (x) DO UPDATE SET z = {sub}, y = excluded.y || '+'{where}")


FORMS = [(f_column, 5), (f_scalar, 3), (f_recursive, 4), (f_truth, 3), (f_latest, 5), (f_random, 1), (f_lookup, 3), (f_upsert, 1)]


def main():
    os.makedirs(OUT, exist_ok=True)
    weights = [w for _, w in FORMS]
    corpus = []
    total = 0
    for i in range(SCHEMAS):
        s = Schema(i)
        s.setup()
        for n in range(PER):
            rng.choices(FORMS, weights)[0][0](s)
            if n % 50 == 49:
                check_state(s)
        check_state(s)
        total += len(s.results)
        corpus.append({"schema": i, "tables": [s.t, s.u], "results": s.results})
        write_luau(OUT, i, "mixed_gen.py", [s.t, s.u], s.stmts)
    errors = write_json(OUT, corpus)
    print(f"{SCHEMAS} schemas, {total} statements ({errors} errors in SQLite), SQLite {sqlite3.sqlite_version}")


main()
