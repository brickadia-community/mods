"""SQLite oracle for sql's compound selects and the functions hex, char, concat, and
concat_ws: UNION, UNION ALL, INTERSECT, and EXCEPT chained over tables with NULLs, repeats,
and mixed types; ORDER BY by number, by name, and by expression, NULLS FIRST and LAST, LIMIT
and OFFSET on the whole result; compound selects in IN, EXISTS, scalar subqueries, FROM,
WITH, INSERT ... SELECT, and CREATE TABLE ... AS; the affinity their columns have there;
recursive WITH tables with UNION and several recursive SELECTs over a graph with cycles;
and the errors. Writes the same corpus format as gen.py.

usage: python -I compound_gen.py <out dir> [schemas] [statements per schema] [seed]

Each statement runs on SQLite as it is made. A result compares in order only when its ORDER
BY sets the order of every row: rows its terms find equal but that differ (1 and 1.0) make
it compare as a multiset, and a LIMIT over such rows is left out. Walks with UNION ALL stop
by depth, as the graph has cycles.
"""
import os
import random
import sqlite3
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from corpus import check_state, tag, write_json, write_luau  # noqa: E402

OUT = sys.argv[1]
SCHEMAS = int(sys.argv[2]) if len(sys.argv) > 2 else 6
PER = int(sys.argv[3]) if len(sys.argv) > 3 else 70
SEED = int(sys.argv[4]) if len(sys.argv) > 4 else 1
rng = random.Random(SEED)

INTS = [None, None, -1, 0, 1, 1, 2, 2, 3, 4, 7]
TEXTS = [None, "1", "2", "2.5", "a", "B", "b", "abc", "", "x y", "10", "1"]
REALS = [None, -1.5, 0.0, 1.0, 1.0, 2.0, 2.5, 3.0, 7.0]


def same_value(x, y):
    """Whether SQLite's comparison finds x and y equal: 1 and 1.0 are, 1 and '1' aren't."""
    if x is None or y is None:
        return x is None and y is None
    if isinstance(x, str) != isinstance(y, str):
        return False
    return x == y


def ambiguous(rows, cols):
    """Whether two rows the terms on columns cols find equal differ in some value's type,
    so that SQLite's order of them is not one the other engine must share."""
    for i in range(len(rows)):
        for j in range(i + 1, len(rows)):
            a, b = rows[i], rows[j]
            if all(same_value(a[c], b[c]) for c in cols) and [tag(v) for v in a] != [tag(v) for v in b]:
                return True
    return False


class Schema:
    """t (id, a INTEGER, b TEXT, c REAL), u (id, x INTEGER, y TEXT, z REAL), g (p, q
    INTEGER), the edges of a graph over 1 to 9 with cycles and loops, and k, the free name
    CREATE TABLE ... AS uses."""

    def __init__(self, i):
        self.i = i
        self.t, self.u, self.g, self.k = f"t{i}", f"u{i}", f"g{i}", f"k{i}"
        self.con = sqlite3.connect(":memory:", isolation_level=None)
        self.stmts = []
        self.results = []

    def run(self, sql, params=None):
        cur = self.con.execute(sql, params if params is not None else ())
        return cur.fetchall()

    def add(self, sql, params=None, ordered=False, cols=None):
        """Runs sql and keeps it. With ordered and cols (the result columns the ORDER BY reads,
        or all of them when None), a result whose order isn't set compares as a multiset."""
        con = self.con
        before = con.total_changes
        r = {"sql": sql, "params": params, "ordered": ordered}
        try:
            cur = con.execute(sql, params if params is not None else ())
            rows = cur.fetchall()
            r["ok"] = True
            if cur.description and not sql.startswith(("CREATE", "DROP")):
                r["columns"] = [d[0] for d in cur.description]
                r["rows"] = [[tag(v) for v in row] for row in rows]
                if ordered and ambiguous(rows, cols if cols is not None else range(len(cur.description))):
                    r["ordered"] = False
            r["changes"] = con.total_changes - before
            r["lastInsertId"] = con.execute("SELECT last_insert_rowid()").fetchone()[0]
        except sqlite3.Error as e:
            r["ok"] = False
            r["error"] = str(e)
        self.stmts.append((sql, params))
        self.results.append(r)
        return r

    def setup(self):
        t, u, g = self.t, self.u, self.g
        self.add(f"CREATE TABLE {t} (id INTEGER PRIMARY KEY, a INTEGER, b TEXT, c REAL) STRICT")
        self.add(f"CREATE TABLE {u} (id INTEGER PRIMARY KEY, x INTEGER, y TEXT, z REAL) STRICT")
        self.add(f"CREATE TABLE {g} (p INTEGER, q INTEGER) STRICT")
        if self.i % 2 == 0:
            self.add(f"CREATE INDEX {g}_p ON {g} (p)")
        for _ in range(rng.randint(8, 12)):
            self.add(f"INSERT INTO {t} (a, b, c) VALUES (?, ?, ?)", [rng.choice(INTS), rng.choice(TEXTS), rng.choice(REALS)])
        for _ in range(rng.randint(6, 10)):
            self.add(f"INSERT INTO {u} (x, y, z) VALUES (?, ?, ?)", [rng.choice(INTS), rng.choice(TEXTS), rng.choice(REALS)])
        # a ring with chords, back edges, and loops, so that walks meet rows they made before;
        # in order, so that SQLite's automatic indexes read a node's edges in the order of the
        # rows
        edges = {(p, p % 9 + 1) for p in range(1, 10)}
        for _ in range(rng.randint(3, 8)):
            edges.add((rng.randint(1, 9), rng.randint(1, 9)))
        for p, q in sorted(edges):
            self.add(f"INSERT INTO {g} (p, q) VALUES (?, ?)", [p, q])


OPS = ["UNION", "UNION", "UNION ALL", "UNION ALL", "INTERSECT", "EXCEPT"]


def cond_t(p=""):
    return rng.choice([f"{p}a > {rng.choice([0, 1, 2])}", f"{p}a IS NOT NULL", f"{p}b IS NULL", f"{p}id % 2 = 0", f"{p}c >= 1", "1", f"{p}a = 1"])


def cond_u(p=""):
    return rng.choice([f"{p}x > {rng.choice([0, 1, 2])}", f"{p}y IS NOT NULL", f"{p}z < 3", f"{p}id % 2 = 1", "1", f"{p}x IS NULL"])


# columns of t and u by kind, and literals, for SELECTs with the same number of columns
T_COLS = {"i": ["a", "id", "a + 1", "a * 2"], "s": ["b", "b || 'x'", "lower(b)"], "r": ["c", "c / 2", "c + 0.5"]}
U_COLS = {"i": ["x", "id", "x - 1"], "s": ["y", "upper(y)", "y || ''"], "r": ["z", "z * 2"]}
LITS = {"i": ["1", "2", "0", "NULL"], "s": ["'a'", "'1'", "'B'", "NULL"], "r": ["1.0", "2.5", "NULL"]}


def kinds(n, mixed):
    if mixed:
        return [rng.choice("isr") for _ in range(n)]
    return [rng.choice("isr")] * n if rng.random() < 0.3 else [rng.choice("isr") for _ in range(n)]


def part(s, ks, alias=False):
    """One SELECT of len(ks) columns, of kinds ks (or another kind, to mix types)."""
    src = rng.choice(["t", "u", "t", "u", "none", "g"])
    if src == "g":
        cols = [rng.choice(["p", "q", "p + q", "NULL"]) for _ in ks]
        sel = ", ".join(cols)
        where = rng.choice(["", f" WHERE p < {rng.randint(2, 8)}", " WHERE p = q"])
        return f"SELECT {sel} FROM {s.g}{where}"
    if src == "none":
        return "SELECT " + ", ".join(rng.choice(LITS[k]) for k in ks)
    pool = T_COLS if src == "t" else U_COLS
    cols = []
    for j, k in enumerate(ks):
        if rng.random() < 0.12:
            k = rng.choice("isr")
        c = rng.choice(pool[k]) if rng.random() < 0.85 else rng.choice(LITS[k])
        if alias:
            c += f" AS c{j + 1}"
        cols.append(c)
    distinct = "DISTINCT " if rng.random() < 0.1 else ""
    tbl = s.t if src == "t" else s.u
    where = "" if rng.random() < 0.4 else " WHERE " + (cond_t() if src == "t" else cond_u())
    return f"SELECT {distinct}{', '.join(cols)} FROM {tbl}{where}"


def compound(s, n_parts=None, n_cols=None, ops=None, mixed=False, alias=False):
    n_cols = n_cols or rng.choice([1, 1, 2, 2, 3])
    n_parts = n_parts or rng.choice([2, 2, 2, 3, 3, 4])
    ks = kinds(n_cols, mixed)
    parts = [part(s, ks, alias=alias and i == 0) for i in range(n_parts)]
    sql = parts[0]
    for p in parts[1:]:
        sql += f" {ops or rng.choice(OPS)} {p}"
    return sql, n_cols


def order_by(n_cols, names=None):
    """An ORDER BY of the result columns, by number or by name, and the columns it reads."""
    picks = rng.sample(range(n_cols), rng.randint(1, n_cols))
    terms = []
    for c in picks:
        ref = str(c + 1) if not names or rng.random() < 0.5 else names[c]
        terms.append(ref + rng.choice(["", " DESC", " ASC", " NULLS FIRST", " DESC NULLS LAST"]))
    return " ORDER BY " + ", ".join(terms), picks


# --- forms ------------------------------------------------------------------------------------

def f_plain(s):
    sql, _ = compound(s, mixed=rng.random() < 0.3)
    s.add(sql)


def f_order(s):
    sql, n = compound(s, alias=True, mixed=rng.random() < 0.2)
    names = [f"c{j + 1}" for j in range(n)]
    ob, picks = order_by(n, names if sql.split(" FROM ")[0].count(" AS c") == n else None)
    full = rng.random() < 0.6
    if full and len(picks) < n:
        ob += ", " + ", ".join(str(c + 1) for c in range(n) if c not in picks)
        picks = list(range(n))
    r = s.add(sql + ob, ordered=True, cols=picks)
    lim = rng.choice(["", " LIMIT 3", " LIMIT 2 OFFSET 1", " LIMIT -1 OFFSET 2", " LIMIT 0", " LIMIT 1, 2"])
    if lim and r.get("ordered"):
        s.add(sql + ob + lim, ordered=True, cols=picks)


def f_limit(s):
    """LIMIT and OFFSET with no ORDER BY, on operators whose rows come out in value order."""
    sql, _ = compound(s, ops=rng.choice(["UNION", "INTERSECT", "EXCEPT"]))
    s.add(sql + rng.choice([" LIMIT 2", " LIMIT 3 OFFSET 1", " LIMIT 1", " LIMIT 5 OFFSET 2"]), ordered=True)


def f_names(s):
    t, u = s.t, s.u
    kind = rng.randint(0, 7)
    if kind == 0:
        s.add(f"SELECT a AS v, b FROM {t} UNION SELECT x, y FROM {u} ORDER BY v, b", ordered=True)
    elif kind == 1:
        s.add(f"SELECT a, b FROM {t} UNION ALL SELECT x AS w, y FROM {u} ORDER BY w DESC, 2", ordered=True)
    elif kind == 2:
        s.add(f"SELECT a, b FROM {t} EXCEPT SELECT x, y FROM {u} ORDER BY {t}.a, b", ordered=True)
    elif kind == 3:
        s.add(f"SELECT a + 1, b FROM {t} UNION SELECT x, y FROM {u} ORDER BY a + 1, 2", ordered=True)
    elif kind == 4:
        s.add(f"SELECT a, b FROM {t} INTERSECT SELECT x, y FROM {u} ORDER BY y, x", ordered=True)
    elif kind == 5:
        s.add(f"SELECT b AS k FROM {t} UNION SELECT y AS k FROM {u} UNION SELECT 'zz' ORDER BY k NULLS LAST", ordered=True)
    elif kind == 6:
        s.add(f"SELECT *, a FROM {t} UNION ALL SELECT *, x FROM {u} ORDER BY id, 5", ordered=True)
    else:
        s.add(f"SELECT {rng.choice(['a', 'c', 'b'])} FROM {t} UNION SELECT {rng.choice(['x', 'z', 'y'])} FROM {u}")


def f_types(s):
    """Repeats across types: 1 and 1.0, '1' and 1, NULLs."""
    t, u = s.t, s.u
    a = rng.choice(["a", "c", "b", "id", "NULL", "1", "1.0", "'1'"])
    b = rng.choice(["x", "z", "y", "id", "NULL", "1", "1.0", "'1'"])
    op = rng.choice(OPS)
    ob = rng.choice(["", "", " ORDER BY 1", " ORDER BY 1 DESC"])
    s.add(f"SELECT {a} FROM {t} {op} SELECT {b} FROM {u}{ob}", ordered=bool(ob))
    s.add(f"SELECT {a}, typeof({a}) FROM {t} {op} SELECT {b}, typeof({b}) FROM {u}{ob}", ordered=bool(ob), cols=[0])


def f_sub(s):
    """Compound selects in subqueries."""
    t, u, g = s.t, s.u, s.g
    op = rng.choice(OPS)
    neg = rng.choice(["", "NOT "])
    kind = rng.randint(0, 11)
    if kind == 0:
        s.add(f"SELECT id, a FROM {t} WHERE a {neg}IN (SELECT x FROM {u} {op} SELECT p FROM {g})")
    elif kind == 1:
        s.add(f"SELECT id, b FROM {t} WHERE b {neg}IN (SELECT y FROM {u} WHERE {cond_u()} {op} SELECT 'a')")
    elif kind == 2:
        s.add(f"SELECT id FROM {t} WHERE {neg}EXISTS (SELECT x FROM {u} WHERE x = {t}.a {op} SELECT p FROM {g} WHERE q = {t}.a)")
    elif kind == 3:
        s.add(f"SELECT id, (SELECT x FROM {u} {op} SELECT a FROM {t}) FROM {t}")
    elif kind == 4:
        s.add(f"SELECT id, (SELECT x FROM {u} WHERE x > {t}.a {op} SELECT {t}.a + 10) FROM {t}")
    elif kind == 5:
        s.add(f"SELECT v, count(*) FROM (SELECT a AS v FROM {t} {op} SELECT x FROM {u}) GROUP BY v ORDER BY v", ordered=True)
    elif kind == 6:
        s.add(f"SELECT * FROM (SELECT a, b FROM {t} {op} SELECT x, y FROM {u}) AS d WHERE d.a IS NOT NULL")
    elif kind == 7:
        s.add(f"SELECT d.v, {t}.id FROM {t} JOIN (SELECT a AS v FROM {t} {op} SELECT x FROM {u}) AS d ON d.v = {t}.a")
    elif kind == 8:
        s.add(f"WITH w AS (SELECT a, b FROM {t} {op} SELECT x, y FROM {u}) SELECT count(*), count(DISTINCT a), max(b) FROM w")
    elif kind == 9:
        s.add(f"WITH w AS (SELECT a FROM {t} WHERE {cond_t()}) SELECT a FROM w {op} SELECT x FROM {u} {rng.choice(OPS)} SELECT a + 1 FROM w")
    elif kind == 10:
        s.add(f"SELECT group_concat(v, ',') FROM (SELECT b AS v FROM {t} {rng.choice(['UNION', 'INTERSECT', 'EXCEPT'])} SELECT y FROM {u})")
    else:
        s.add(f"SELECT id, (SELECT count(*) FROM (SELECT x FROM {u} WHERE x <= {t}.a {op} SELECT p FROM {g} WHERE p <= {t}.a)) FROM {t}")


def f_affinity(s):
    """The affinity of a compound select's columns: an IN and a scalar subquery take the last
    SELECT's, a subquery in FROM and a WITH table the first one's, unless the others mix."""
    t, u = s.t, s.u
    left = rng.choice(["a", "b", "c", "5", "'1'", "NULL", "CAST(b AS INTEGER)", "a || ''"])
    right = rng.choice(["x", "y", "z", "9", "'2'", "CAST(x AS TEXT)", "y || ''"])
    op = rng.choice(OPS)
    probe = rng.choice(["1", "'1'", "2", "'2'", "1.0", "'abc'"])
    kind = rng.randint(0, 3)
    if kind == 0:
        s.add(f"SELECT {probe} IN (SELECT {left} FROM {t} {op} SELECT {right} FROM {u}), {probe} IN (SELECT {right} FROM {u} {op} SELECT {left} FROM {t})")
    elif kind == 1:
        s.add(f"SELECT (SELECT {left} FROM {t} {op} SELECT {right} FROM {u} ORDER BY 1 LIMIT 1) = {probe}")
    elif kind == 2:
        s.add(f"SELECT v, v = {probe}, typeof(v) FROM (SELECT {left} AS v FROM {t} {op} SELECT {right} FROM {u})")
    else:
        s.add(f"WITH w(v) AS (SELECT {right} FROM {u} {op} SELECT {left} FROM {t}) SELECT v, v = {probe}, v > {probe} FROM w")


def f_write(s):
    """INSERT ... SELECT and CREATE TABLE ... AS of compound selects."""
    t, u, k = s.t, s.u, s.k
    op = rng.choice(OPS)
    kind = rng.randint(0, 4)
    if kind == 0:
        s.add(f"INSERT INTO {t} (a, b, c) SELECT x, y, z FROM {u} WHERE {cond_u()} {op} SELECT a, b, c FROM {t} WHERE {cond_t()}")
    elif kind == 1:
        s.add(f"INSERT INTO {u} (x, y) SELECT a, b FROM {t} {op} SELECT 9, 'n' ORDER BY 1 DESC, 2 LIMIT 3 RETURNING id, x, y")
    elif kind == 2:
        s.add(f"INSERT INTO {t} (a) WITH w AS (SELECT x FROM {u}) SELECT x FROM w {op} SELECT 4")
    else:
        q = rng.choice([
            f"SELECT a, b FROM {t} {op} SELECT x, y FROM {u}",
            f"SELECT c AS r FROM {t} {op} SELECT z FROM {u}",
            f"SELECT id, b AS name FROM {t} {op} SELECT id, y FROM {u} ORDER BY 1 DESC, 2",
            f"SELECT a FROM {t} {op} SELECT 3 {rng.choice(OPS)} SELECT x FROM {u}",
            f"SELECT CAST(a AS TEXT) AS s FROM {t} {op} SELECT y FROM {u}",
            f"SELECT b FROM {t} {op} SELECT 'q' ORDER BY 1 LIMIT 4",
        ])
        r = s.add(f"CREATE TABLE {k} AS {q}")
        if r["ok"]:
            s.add(f"SELECT * FROM {k} ORDER BY rowid", ordered=True)
            cols = [c[1] for c in s.con.execute(f'PRAGMA table_info("{k}")')]
            s.add(f"SELECT {', '.join(f'typeof({c})' for c in cols)} FROM {k} ORDER BY rowid", ordered=True)
            s.add(f"DROP TABLE {k}")
        return
    s.add(f"SELECT * FROM {t} ORDER BY id", ordered=True)
    s.add(f"SELECT * FROM {u} ORDER BY id", ordered=True)


def f_errors(s):
    t, u, g = s.t, s.u, s.g
    s.add(rng.choice([
        f"SELECT a, b FROM {t} UNION SELECT x FROM {u}",
        f"SELECT a FROM {t} UNION ALL SELECT x, y FROM {u} UNION SELECT 1",
        f"SELECT a FROM {t} UNION SELECT x FROM {u} INTERSECT SELECT 1, 2",
        f"SELECT * FROM {t} EXCEPT SELECT * FROM {g}",
        f"SELECT a FROM {t} UNION SELECT x FROM {u} ORDER BY 2",
        f"SELECT a FROM {t} UNION SELECT x FROM {u} ORDER BY 0",
        f"SELECT a FROM {t} UNION SELECT x FROM {u} ORDER BY b",
        f"SELECT a FROM {t} UNION SELECT x FROM {u} ORDER BY a + 1",
        f"SELECT a FROM {t} UNION SELECT x FROM {u} ORDER BY nope",
        f"SELECT a FROM {t} UNION SELECT x FROM {u} ORDER BY count(*)",
        f"SELECT a FROM {t} ORDER BY a UNION SELECT x FROM {u}",
        f"SELECT a FROM {t} LIMIT 1 UNION SELECT x FROM {u}",
        f"SELECT a FROM {t} UNION SELECT x FROM {u} LIMIT 1 UNION SELECT 2",
        f"SELECT a FROM {t} UNION WITH w AS (SELECT 1) SELECT * FROM w",
        f"SELECT a FROM {t} UNION (SELECT x FROM {u})",
        f"SELECT a FROM {t} UNION",
        f"SELECT a FROM {t} UNION ALL ALL SELECT x FROM {u}",
        f"SELECT (SELECT a, b FROM {t} UNION SELECT x, y FROM {u})",
        f"SELECT 1 IN (SELECT a, b FROM {t} UNION SELECT x, y FROM {u})",
        f"SELECT a FROM {t} UNION SELECT nope FROM {u}",
        f"SELECT a FROM {t} UNION SELECT x FROM nope",
        f"SELECT a FROM {t} UNION SELECT x FROM {u} ORDER BY {u}.y",
        f"SELECT a FROM {t} INTERSECT SELECT x FROM {u} LIMIT 'x'",
        f"SELECT a FROM {t} UNION SELECT x FROM {u} ORDER BY 1.5",
        f"SELECT a FROM {t} UNION SELECT x FROM {u} ORDER BY -1",
        f"SELECT a FROM {t} EXCEPT SELECT x FROM {u} GROUP BY 2",
    ]))


def f_funcs(s):
    t, u = s.t, s.u
    kind = rng.randint(0, 5)
    if kind == 0:
        s.add(f"SELECT id, hex(a), hex(b), hex(c), hex(NULL), hex(a + c) FROM {t}")
    elif kind == 1:
        s.add(f"SELECT id, concat(a, b, c), concat(b), concat(NULL, a), concat(c, '-', a) FROM {t}")
    elif kind == 2:
        sep = rng.choice(["','", "''", "NULL", "b", "a", "' - '", "c"])
        s.add(f"SELECT id, concat_ws({sep}, a, b, c), concat_ws({sep}, NULL), concat_ws({sep}, b, NULL, b) FROM {t}")
    elif kind == 3:
        s.add(f"SELECT id, hex(char(a + 64, coalesce(a, 0) + 97)), char(72, 105), hex(char(c)), hex(char(b)), length(char(a + 960, 8364)) FROM {t}")
    elif kind == 4:
        s.add(f"SELECT concat(x, y), concat_ws('|', x, y, z), hex(y || x) FROM {u} {rng.choice(['UNION', 'EXCEPT'])} SELECT concat(a, b), concat_ws('|', a, b, c), hex(b || a) FROM {t}")
    else:
        s.add(f"SELECT hex(concat_ws(char(44), b, y)), typeof(concat(a)), typeof(concat_ws(NULL, a)), typeof(hex(b)) FROM {t} JOIN {u} ON {u}.id = {t}.id")


# --- recursive WITH with UNION ---------------------------------------------------------------

def r_union(s):
    g, t = s.g, s.t
    start = rng.randint(1, 9)
    kind = rng.randint(0, 13)
    rec = rng.choice(["", "RECURSIVE "])
    if kind == 0:
        s.add(f"WITH {rec}w(n) AS (SELECT {start} UNION SELECT q FROM {g} JOIN w ON {g}.p = w.n) SELECT n FROM w", ordered=True)
    elif kind == 1:
        s.add(f"WITH {rec}w(n) AS (SELECT {start} UNION SELECT q FROM w, {g} WHERE p = n) SELECT count(*), sum(n), max(n), min(n) FROM w")
    elif kind == 2:
        s.add(f"WITH {rec}w(n, d) AS (SELECT {start}, 0 UNION SELECT q, d + 1 FROM w JOIN {g} ON p = n WHERE d < {rng.randint(1, 5)}) SELECT n, d FROM w", ordered=True)
    elif kind == 3:
        lim = rng.randint(0, 8)
        off = rng.choice(["", f" OFFSET {rng.randint(0, 3)}"])
        s.add(f"WITH {rec}w(n) AS (SELECT {start} UNION SELECT q FROM w JOIN {g} ON p = n LIMIT {lim}{off}) SELECT n FROM w", ordered=True)
    elif kind == 4:
        o = rng.choice(["1", "1 DESC", "q", "q DESC", "n"])
        s.add(f"WITH {rec}w(n) AS (SELECT {start} UNION SELECT q FROM w JOIN {g} ON p = n ORDER BY {o}) SELECT n FROM w", ordered=True)
    elif kind == 5:
        # undirected: two recursive SELECTs
        s.add(f"WITH {rec}w(n) AS (SELECT {start} UNION SELECT q FROM w JOIN {g} ON p = n UNION SELECT p FROM w JOIN {g} ON q = n) SELECT n FROM w", ordered=True)
    elif kind == 6:
        # several initial SELECTs
        a, b = rng.randint(1, 9), rng.randint(1, 9)
        op = rng.choice(["UNION", "UNION ALL"])
        s.add(f"WITH {rec}w(n) AS (SELECT {a} {op} SELECT {b} UNION SELECT q FROM w JOIN {g} ON p = n WHERE q < {rng.randint(4, 10)}) SELECT n FROM w", ordered=True)
    elif kind == 7:
        s.add(f"WITH {rec}w(n) AS (SELECT p FROM {g} WHERE p <= {rng.randint(1, 4)} UNION SELECT q FROM w JOIN {g} ON p = n) SELECT n FROM w ORDER BY n", ordered=True)
    elif kind == 8:
        s.add(f"WITH {rec}w(n, path) AS (SELECT {start}, '{start}' UNION SELECT q, path || '>' || q FROM w JOIN {g} ON p = n WHERE length(path) < {rng.randint(3, 9)}) SELECT path FROM w ORDER BY path", ordered=True)
    elif kind == 9:
        s.add(f"SELECT {t}.id, (WITH {rec}w(n) AS (SELECT {t}.a UNION SELECT q FROM w JOIN {g} ON p = n) SELECT count(*) FROM w) FROM {t}")
    elif kind == 10:
        s.add(f"WITH {rec}w(n) AS (SELECT {start} UNION SELECT q FROM w JOIN {g} ON p = n) SELECT {t}.id FROM {t} WHERE {t}.a IN (SELECT n FROM w) ORDER BY {t}.id", ordered=True)
    elif kind == 11:
        # values that compare equal across types are one row
        s.add(f"WITH {rec}w(v) AS (SELECT 1 UNION SELECT CASE WHEN v < 3 THEN v + 1.0 ELSE v END FROM w) SELECT v, typeof(v) FROM w", ordered=True)
    elif kind == 12:
        s.add(f"WITH {rec}w(n, k) AS (SELECT {start}, 0 UNION ALL SELECT q, k + 1 FROM w JOIN {g} ON p = n WHERE k < 3 UNION ALL SELECT p, k + 1 FROM w JOIN {g} ON q = n WHERE k < 2) SELECT n, k FROM w", ordered=True)
    else:
        s.add(f"WITH {rec}w(n) AS (SELECT {start} UNION SELECT q FROM w JOIN {g} ON p = n), r AS (SELECT n FROM w UNION SELECT n + 100 FROM w) SELECT * FROM r ORDER BY 1", ordered=True)


def r_errors(s):
    g = s.g
    s.add(rng.choice([
        f"WITH w(n) AS (SELECT 1 UNION SELECT q FROM w JOIN {g} ON p = n UNION ALL SELECT n FROM w) SELECT * FROM w",
        f"WITH w(n) AS (SELECT 1 UNION ALL SELECT q FROM w JOIN {g} ON p = n UNION SELECT q FROM w JOIN {g} ON p = n) SELECT * FROM w",
        f"WITH w(n) AS (SELECT n FROM w UNION SELECT 1) SELECT * FROM w",
        f"WITH w(n) AS (SELECT 1 UNION SELECT count(*) FROM w) SELECT * FROM w",
        f"WITH w(n) AS (SELECT 1 UNION SELECT q, p FROM w JOIN {g} ON p = n) SELECT * FROM w",
        f"WITH w(n) AS (SELECT 1 UNION SELECT q FROM w JOIN {g} ON p = n UNION SELECT q, 1 FROM w JOIN {g} ON p = n) SELECT * FROM w",
        f"WITH w(n) AS (SELECT 1 UNION SELECT w.n FROM w, w AS v) SELECT * FROM w",
        f"WITH w(n) AS (SELECT 1 INTERSECT SELECT q FROM w JOIN {g} ON p = n) SELECT * FROM w",
        f"WITH w(n) AS (SELECT 1 EXCEPT SELECT q FROM w JOIN {g} ON p = n) SELECT * FROM w",
        f"WITH w(n) AS (SELECT 1 UNION SELECT q FROM w JOIN {g} ON p = n ORDER BY 2) SELECT * FROM w",
        f"WITH w(n) AS (SELECT 1 UNION SELECT q FROM w JOIN {g} ON p = n ORDER BY nope) SELECT * FROM w",
        f"WITH w(n, m) AS (SELECT 1 UNION SELECT q FROM w JOIN {g} ON p = n) SELECT * FROM w",
    ]))


FORMS = [(f_plain, 14), (f_order, 14), (f_limit, 4), (f_names, 5), (f_types, 6), (f_sub, 12), (f_affinity, 8), (f_write, 5), (f_errors, 5), (f_funcs, 6), (r_union, 16), (r_errors, 3)]


def fixed(s):
    """Hand-picked forms: which of equal rows of other types a compound select keeps, with
    and without ORDER BY; long chains; NULLs; empty sides; and the forms of every function."""
    t, u, g = s.t, s.u, s.g
    for sql, ordered in [
        ("SELECT 1 UNION SELECT 1.0", False),
        ("SELECT 1.0 UNION SELECT 1", False),
        ("SELECT 1 UNION ALL SELECT 1.0 UNION SELECT 2", False),
        ("SELECT 1 INTERSECT SELECT 1.0", False),
        ("SELECT 1.0 EXCEPT SELECT 2", False),
        ("SELECT 1 UNION SELECT 1.0 ORDER BY 1", True),
        ("SELECT 1.0 UNION SELECT 1 ORDER BY 1", True),
        ("SELECT 3 UNION SELECT 1 UNION SELECT 'x' UNION SELECT NULL UNION SELECT 2.5", True),
        ("SELECT 3 UNION ALL SELECT 1 EXCEPT SELECT 5", True),
        ("SELECT NULL UNION SELECT NULL", False),
        ("SELECT NULL INTERSECT SELECT NULL", False),
        ("SELECT NULL EXCEPT SELECT NULL", False),
        ("SELECT 1, NULL UNION SELECT 1, NULL UNION ALL SELECT 1, NULL", False),
        ("SELECT 1 UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 UNION SELECT 5 ORDER BY 1 DESC", True),
        ("SELECT 1 UNION ALL SELECT 2 UNION ALL SELECT 1 UNION ALL SELECT 2 UNION ALL SELECT 1 ORDER BY 1", True),
        ("SELECT 5 EXCEPT SELECT 5 UNION SELECT 6 INTERSECT SELECT 6 UNION ALL SELECT 7", True),
        ("SELECT 'b' UNION SELECT 'B' UNION SELECT 'a' ORDER BY 1", True),
        ("SELECT 'b' AS k UNION SELECT 'a' ORDER BY k DESC", True),
        ("SELECT 2 AS k UNION SELECT 1 AS j ORDER BY j", True),
        ("SELECT 1 UNION SELECT 2 ORDER BY 1 LIMIT 1 OFFSET 1", True),
        ("SELECT 1 UNION ALL SELECT 2 LIMIT 0", True),
        ("SELECT 1 UNION ALL SELECT 2 ORDER BY 1 NULLS LAST LIMIT 5 OFFSET 1", True),
        (f"SELECT a FROM {t} WHERE 0 UNION SELECT x FROM {u} WHERE 0", False),
        (f"SELECT a FROM {t} WHERE 0 EXCEPT SELECT x FROM {u}", False),
        (f"SELECT a FROM {t} INTERSECT SELECT a FROM {t}", True),
        (f"SELECT a FROM {t} EXCEPT SELECT a FROM {t}", False),
        (f"SELECT a FROM {t} UNION ALL SELECT a FROM {t} ORDER BY 1", True),
        (f"SELECT a, b FROM {t} UNION SELECT a, b FROM {t} ORDER BY 2 DESC, 1", True),
        (f"SELECT * FROM {t} UNION SELECT * FROM {u}", True),
        (f"SELECT * FROM {t} INTERSECT SELECT * FROM {t} ORDER BY 1 DESC", True),
        (f"SELECT DISTINCT a FROM {t} UNION ALL SELECT DISTINCT x FROM {u}", False),
        (f"SELECT a, count(*) FROM {t} GROUP BY a UNION SELECT x, count(*) FROM {u} GROUP BY x ORDER BY 1, 2", True),
        (f"SELECT max(a) FROM {t} UNION SELECT min(x) FROM {u}", True),
        (f"SELECT a FROM {t} UNION SELECT x FROM {u} ORDER BY 1 DESC NULLS FIRST", True),
        (f"SELECT a FROM {t} UNION SELECT x FROM {u} ORDER BY 1 NULLS LAST", True),
        (f"SELECT (SELECT 5 UNION SELECT 4)", False),
        (f"SELECT (SELECT 5 UNION ALL SELECT 4)", False),
        (f"SELECT EXISTS (SELECT 1 EXCEPT SELECT 1), EXISTS (SELECT 1 INTERSECT SELECT 1)", False),
        (f"SELECT 2 IN (SELECT 1 UNION SELECT 2), NULL IN (SELECT 1 UNION SELECT 2), 3 IN (SELECT 1 UNION SELECT NULL)", False),
        (f"SELECT * FROM (SELECT 1 AS a UNION SELECT 2) AS l JOIN (SELECT 2 AS b UNION SELECT 3) AS r ON l.a = r.b", False),
        (f"WITH w AS (SELECT 1 AS v UNION SELECT 2) SELECT * FROM w UNION ALL SELECT * FROM w ORDER BY 1", True),
        (f"WITH w AS (SELECT a FROM {t}) SELECT * FROM w INTERSECT SELECT x FROM {u}", True),
        (f"SELECT id FROM {t} WHERE a IN (SELECT 1 UNION SELECT 2) ORDER BY id", True),
        (f"SELECT id FROM {t} WHERE b IN (SELECT y FROM {u} INTERSECT SELECT b FROM {t}) ORDER BY id", True),
        (f"SELECT id FROM {t} WHERE a NOT IN (SELECT x FROM {u} EXCEPT SELECT NULL) ORDER BY id", True),
        (f"SELECT id, (SELECT b FROM {t} AS i WHERE i.id = {t}.id UNION SELECT 'zz' ORDER BY 1 DESC) FROM {t}", False),
        (f"SELECT id, (SELECT b FROM {t} AS i WHERE i.id = {t}.id UNION SELECT 'zz') FROM {t}", False),
        (f"SELECT id, (SELECT count(*) FROM (SELECT x FROM {u} UNION SELECT {t}.a)) FROM {t}", False),
        ("SELECT hex(''), hex('abc'), hex('é'), hex(12), hex(-7), hex(1.5), hex(-0.0), hex(1e100), hex(NULL), typeof(hex(NULL))", False),
        # no surrogate code points (U+D800 to U+DFFF): SQLite writes their three bytes, which
        # aren't UTF-8, where sql's char() gives U+FFFD (see the docs' differences from SQLite)
        ("SELECT hex(char(65, 66.9, '67', 'x', NULL, -1, 1114112, 233, 8364, 128512, 55295, 57344))", False),
        ("SELECT char(), typeof(char()), char(72, 101, 108, 108, 111), char(233, 8364, 128512)", False),
        ("SELECT hex(char('1e2')), hex(char(' 65')), hex(char('65.9')), hex(char(9.3e18)), hex(char(-9.3e18)), hex(char(0))", False),
        ("SELECT concat(1, 2.5, 'x', NULL, 1e20, -0.0), concat(NULL), concat(NULL, NULL), typeof(concat(NULL))", False),
        ("SELECT concat_ws(',', NULL, 1, NULL, 2), concat_ws(NULL, 1, 2), concat_ws(',', NULL), concat_ws(1.5, 'a', 'b'), concat_ws('', 'a', 'b')", False),
        ("SELECT concat()", False),
        ("SELECT concat_ws(',')", False),
        ("SELECT hex()", False),
        ("SELECT hex(1, 2)", False),
        ("SELECT concat(char(65, 66), hex(10)), concat_ws(char(45), hex(1), char(97))", False),
        (f"WITH RECURSIVE w(n) AS (SELECT 1 UNION SELECT q FROM w JOIN {g} ON p = n) SELECT * FROM w", True),
        (f"WITH RECURSIVE w(n) AS (SELECT 1 UNION ALL SELECT 1 UNION SELECT q FROM w JOIN {g} ON p = n) SELECT * FROM w", True),
        (f"WITH RECURSIVE w(n) AS (SELECT 5 UNION SELECT 1 UNION SELECT q FROM w JOIN {g} ON p = n WHERE q < 4) SELECT * FROM w", True),
        (f"WITH RECURSIVE w(n) AS (SELECT 1 UNION SELECT n FROM w) SELECT * FROM w", True),
        (f"WITH RECURSIVE w(n) AS (SELECT 1 UNION SELECT n % 4 + 1 FROM w) SELECT * FROM w", True),
        (f"WITH RECURSIVE w(n) AS (SELECT 1 UNION SELECT n % 4 + 1 FROM w UNION SELECT n % 3 + 5 FROM w) SELECT * FROM w", True),
        (f"WITH RECURSIVE w(n) AS (SELECT 1 UNION SELECT n % 4 + 1 FROM w LIMIT 2 OFFSET 1) SELECT * FROM w", True),
        (f"WITH RECURSIVE w(n, m) AS (SELECT 1, NULL UNION SELECT n, NULL FROM w UNION SELECT n + 1, m FROM w WHERE n < 4) SELECT * FROM w", True),
        (f"WITH RECURSIVE w(s) AS (SELECT 'a' UNION SELECT substr(s || 'ab', 1, 3) FROM w) SELECT * FROM w", True),
        (f"WITH RECURSIVE w(n) AS (SELECT 1 UNION SELECT q FROM w JOIN {g} ON p = n ORDER BY 1 DESC LIMIT 4) SELECT * FROM w", True),
        (f"WITH RECURSIVE w(n) AS (SELECT 1 UNION SELECT DISTINCT q FROM w, {g} WHERE p = n) SELECT count(*) FROM w", False),
        (f"WITH RECURSIVE w(n) AS (SELECT a FROM {t} WHERE a IS NOT NULL UNION SELECT n - 1 FROM w WHERE n > 0) SELECT n FROM w ORDER BY n", True),
        (f"SELECT x, (WITH RECURSIVE w(n) AS (SELECT {u}.x UNION SELECT q FROM w JOIN {g} ON p = n) SELECT group_concat(n, '') FROM w) FROM {u}", False),
        (f"WITH RECURSIVE w(n) AS (SELECT 1 UNION SELECT q FROM w JOIN {g} ON p = n) SELECT n FROM w UNION ALL SELECT n FROM w ORDER BY 1", True),
        (f"WITH RECURSIVE w(n) AS (SELECT 1 UNION SELECT q FROM w JOIN {g} ON p = n) INSERT INTO {u} (x) SELECT n FROM w ORDER BY n RETURNING x", False),
        (f"SELECT * FROM {u} ORDER BY id", True),
    ]:
        s.add(sql, ordered=ordered)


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
                if n % 25 == 24:
                    check_state(s)
        check_state(s)
        res = s.results
        total += len(res)
        corpus.append({"schema": i, "tables": [s.t, s.u, s.g, s.k], "results": res})
        write_luau(OUT, i, "compound_gen.py", [s.t, s.u, s.g, s.k], s.stmts)
    errors = write_json(OUT, corpus)
    print(f"{SCHEMAS + 1} schemas, {total} statements ({errors} errors in SQLite), SQLite {sqlite3.sqlite_version}")


main()
