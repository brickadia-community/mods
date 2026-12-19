"""SQLite oracle for sql's write statements: INSERT ... SELECT (with WITH, upserts, and
RETURNING), UPDATE ... FROM, UPDATE OR IGNORE, REPLACE, FAIL, ABORT, and ROLLBACK, CREATE
TABLE ... AS, ALTER TABLE RENAME TO, RENAME COLUMN, and DROP COLUMN, AUTOINCREMENT row ids,
and result column aliases read by subqueries in ORDER BY, HAVING, and GROUP BY; with NULLs
and the errors. Writes the same corpus format as gen.py.

usage: python -I write_gen.py <out dir> [schemas] [forms per schema] [seed]

Each statement runs on SQLite as it is made, so the forms can follow the tables' state.
Every SELECT a write reads has a total ORDER BY, so the rows go in the same order in both
engines, and no UPDATE ... FROM row matches two rows that would set different values. A
new table only takes a name whose storage slot is free in the corpus runner (each table
keeps the slot it was made in when renamed).
"""
import os
import random
import sqlite3
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from corpus import result, write_json, write_luau  # noqa: E402

OUT = sys.argv[1]
SCHEMAS = int(sys.argv[2]) if len(sys.argv) > 2 else 6
PER = int(sys.argv[3]) if len(sys.argv) > 3 else 60
SEED = int(sys.argv[4]) if len(sys.argv) > 4 else 1
rng = random.Random(SEED)

INTS = [None, -2, -1, 0, 1, 2, 2, 3, 4, 5, 7, 9]
TEXTS = [None, "1", "2", "3", "2.5", "a", "B", "abc", "", "x y", "10", "k0", "k1"]
REALS = [None, -1.5, 0.0, 0.5, 1.0, 2.0, 2.5, 3.0, 4.25, 6.0]
OR_ACTIONS = ["", "", "OR IGNORE ", "OR REPLACE ", "OR FAIL ", "OR ABORT ", "OR ROLLBACK "]


class Schema:
    """t (id, a INTEGER, b TEXT UNIQUE, c REAL); u (an AUTOINCREMENT id, x INTEGER NOT NULL
    DEFAULT 0, y TEXT, z REAL); w (p, q, r, s), whose columns ALTER changes, with an index on
    s in even schemas; and the free names c, d, and e for CREATE TABLE ... AS."""

    def __init__(self, i):
        self.i = i
        self.t, self.u, self.w = f"t{i}", f"u{i}", f"w{i}"
        self.free = [f"c{i}", f"d{i}", f"e{i}"]
        # each storage slot's table, by slot name
        self.slots = {n: n for n in (self.t, self.u, self.w)}
        for n in self.free:
            self.slots[n] = None
        self.con = sqlite3.connect(":memory:", isolation_level=None)
        self.stmts = []
        self.results = []
        self.added = 0

    def add(self, sql, params=None, ordered=False):
        # an ALTER TABLE that checks the rows reports the columns of that check
        r = result(self.con, sql, params, ordered, not sql.startswith(("ALTER", "CREATE", "DROP")))
        self.stmts.append((sql, params, ordered))
        self.results.append(r)
        return r["ok"]

    def tables(self):
        return [r[0] for r in self.con.execute("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite%'")]

    def exists(self, name):
        return name.lower() in (n.lower() for n in self.tables())

    def cols(self, name):
        return [r[1] for r in self.con.execute(f'PRAGMA table_info("{name}")')]

    def made(self):
        """The tables CREATE TABLE ... AS made, still there."""
        return [v for k, v in self.slots.items() if k in self.free and v]

    def renamed(self, old, new):
        for k, v in self.slots.items():
            if v and v.lower() == old.lower():
                self.slots[k] = new

    def dropped(self, name):
        for k, v in self.slots.items():
            if v and v.lower() == name.lower():
                self.slots[k] = None

    def setup(self):
        t, u, w, i = self.t, self.u, self.w, self.i
        self.add(f"CREATE TABLE {t} (id INTEGER PRIMARY KEY, a INTEGER, b TEXT UNIQUE, c REAL) STRICT")
        if i % 2:
            self.add(f"CREATE TABLE {u} (id INTEGER, x INTEGER NOT NULL DEFAULT 0, y TEXT, z REAL, PRIMARY KEY (id AUTOINCREMENT)) STRICT")
        else:
            self.add(f"CREATE TABLE {u} (id INTEGER PRIMARY KEY AUTOINCREMENT, x INTEGER NOT NULL DEFAULT 0, y TEXT, z REAL) STRICT")
        self.add(f"CREATE TABLE {w} (p INTEGER, q TEXT, r REAL, s INTEGER DEFAULT 5) STRICT")
        if i % 2 == 0:
            self.add(f"CREATE INDEX {w}_s ON {w} (s)")
        for _ in range(rng.randint(8, 14)):
            self.add(f"INSERT OR IGNORE INTO {t} (a, b, c) VALUES (?, ?, ?)", [rng.choice(INTS), rng.choice(TEXTS), rng.choice(REALS)])
        for _ in range(rng.randint(5, 10)):
            self.add(f"INSERT INTO {u} (x, y, z) VALUES (?, ?, ?)", [rng.choice(INTS[1:]), rng.choice(TEXTS), rng.choice(REALS)])
        for _ in range(rng.randint(3, 6)):
            self.add(f"INSERT INTO {w} (p, q, r) VALUES (?, ?, ?)", [rng.choice(INTS), rng.choice(TEXTS), rng.choice(REALS)])


def tcond(s, p=None):
    p = (p or s.t) + "."
    return rng.choice([
        f"{p}a > {rng.choice([0, 1, 2, 3])}",
        f"{p}a IS NOT NULL",
        f"{p}a IS NULL",
        f"{p}id % 2 = 0",
        f"{p}c >= 1",
        f"{p}id > {rng.randint(1, 6)}",
        "1",
    ])


def ucond(s, p=None):
    p = (p or s.u) + "."
    return rng.choice([f"{p}x > {rng.choice([0, 1, 2])}", f"{p}y IS NOT NULL", f"{p}z < 3", f"{p}id % 2 = 1", "1"])


def returning():
    return rng.choice(["", "", "", " RETURNING *", " RETURNING id", " RETURNING id, typeof(id)"])


# --- INSERT ... SELECT -----------------------------------------------------------------------

def f_insert_select(s):
    t, u = s.t, s.u
    act = rng.choice(OR_ACTIONS)
    ret = returning()
    kind = rng.randint(0, 13)
    if kind == 0:
        s.add(f"INSERT {act}INTO {t} (a, b, c) SELECT x, y, z FROM {u} WHERE {ucond(s)} ORDER BY id{ret}")
    elif kind == 1:
        s.add(f"INSERT {act}INTO {t} (a, b) SELECT a + {rng.randint(1, 9)}, b || '{rng.choice(['', '2', 'k'])}' FROM {t} WHERE {tcond(s)} ORDER BY id{ret}")
    elif kind == 2:
        lim = rng.choice(["", f" LIMIT {rng.randint(0, 4)}", f" LIMIT {rng.randint(1, 4)} OFFSET {rng.randint(0, 3)}"])
        s.add(f"INSERT {act}INTO {u} (x, y) SELECT a, b FROM {t} WHERE {tcond(s)} ORDER BY id{lim}{ret}")
    elif kind == 3:
        s.add(f"INSERT {act}INTO {u} (id, x, y) SELECT id + {rng.choice([0, 3, 20, 100])}, coalesce(a, 0), b FROM {t} WHERE {tcond(s)} ORDER BY id{ret}")
    elif kind == 4:
        up = rng.choice([
            "DO NOTHING",
            f"DO UPDATE SET a = excluded.a, c = coalesce({t}.c, 0) + 1",
            f"DO UPDATE SET a = {t}.a + 100 WHERE excluded.a > 1",
        ])
        tgt = rng.choice(["(b) ", "(b) ", ""]) if up != "DO NOTHING" else rng.choice(["(b) ", "", "(id) "])
        if not tgt:
            up = "DO NOTHING" if rng.random() < 0.5 else up
            if up != "DO NOTHING":
                tgt = "(b) "
        where = rng.choice([" WHERE true", f" WHERE {ucond(s)}"])
        s.add(f"INSERT INTO {t} (a, b, c) SELECT x, y, z FROM {u}{where} ORDER BY id ON CONFLICT {tgt}{up}{ret}")
    elif kind == 5:
        # ON after a SELECT that ends with its FROM tables would be that table's ON
        s.add(f"INSERT INTO {t} (a, b) SELECT x, y FROM {u} ON CONFLICT DO NOTHING")
    elif kind == 6:
        w = rng.choice([
            f"WITH k AS (SELECT a, b FROM {t} WHERE {tcond(s)}) INSERT {act}INTO {u} (x, y) SELECT coalesce(a, -1), b FROM k ORDER BY a, b{ret}",
            f"INSERT {act}INTO {u} (x, y) WITH k AS (SELECT a, b FROM {t} WHERE a IS NOT NULL) SELECT a * 2, b FROM k ORDER BY a, b{ret}",
            f"WITH k(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM k WHERE n < {rng.randint(1, 5)}) INSERT {act}INTO {t} (a, b) SELECT n, 'k' || n FROM k ORDER BY n{ret}",
        ])
        s.add(w)
    elif kind == 7:
        s.add(f"INSERT {act}INTO {t} (a, b, c) SELECT ?1, ?2, ?3{ret}", [rng.choice(INTS), rng.choice(TEXTS), rng.choice(REALS)])
    elif kind == 8:
        s.add(f"INSERT {act}INTO {t} (a, b) SELECT count(*), 'n' || count(*) FROM {u} WHERE {ucond(s)}{ret}")
    elif kind == 9:
        s.add(f"INSERT {act}INTO {t} (a, c) SELECT x, sum(z) FROM {u} GROUP BY x ORDER BY x{ret}")
    elif kind == 10:
        s.add(f"INSERT {act}INTO {u} (x, y) SELECT DISTINCT {rng.choice(['a', 'coalesce(a, 0)'])}, NULL FROM {t} ORDER BY 1{ret}")
    elif kind == 11:
        s.add(f"INSERT {act}INTO {u} (x, y, z) SELECT {t}.id, {u}.y, {t}.c FROM {t} JOIN {u} ON {u}.x = {t}.a ORDER BY {t}.id, {u}.id{ret}")
    elif kind == 12:
        s.add(rng.choice([
            f"INSERT INTO {t} SELECT x, y FROM {u}",
            f"INSERT INTO {t} (a, b) SELECT x FROM {u}",
            f"INSERT INTO {t} (a) SELECT x, y FROM {u}",
            f"INSERT INTO {t} (a, nope) SELECT x, y FROM {u}",
            f"INSERT INTO {t} (a) SELECT nope FROM {u}",
            f"INSERT INTO {t} (a) SELECT x FROM nope",
            f"INSERT INTO {t} (a) SELECT y FROM {u} ORDER BY id",
            f"INSERT INTO {t} SELECT * FROM {t} ORDER BY id",
            f"INSERT INTO {t} SELECT id + 1000, a, b || 'c', c FROM {t} ORDER BY id{ret}",
            f"INSERT INTO {u} SELECT NULL, coalesce(x, 0), y, z FROM {u} ORDER BY id{ret}",
            f"INSERT INTO {t} (a) SELECT (SELECT max(x) FROM {u}) + id FROM {t} WHERE id < 3 ORDER BY id{ret}",
        ]))
    else:
        # the whole SELECT is read before the first row goes in
        s.add(f"INSERT {act}INTO {t} (a, b, c) SELECT a, b || 'x', c FROM {t} WHERE b IS NOT NULL ORDER BY id{ret}")


# --- UPDATE ... FROM -------------------------------------------------------------------------

def f_update_from(s):
    t, u = s.t, s.u
    ret = returning()
    kind = rng.randint(0, 11)
    act = rng.choice(["", "OR IGNORE ", "OR REPLACE ", "OR ABORT "])
    if kind == 0:
        s.add(f"UPDATE {act}{t} SET a = {u}.x, c = {u}.z FROM {u} WHERE {u}.id = {t}.id AND {ucond(s)}{ret}")
    elif kind == 1:
        s.add(f"UPDATE {t} AS q SET c = g.n FROM (SELECT x, count(*) AS n FROM {u} GROUP BY x) AS g WHERE g.x = q.a{ret}")
    elif kind == 2:
        s.add(f"UPDATE {act}{u} SET y = {t}.b || 'z', z = {t}.c FROM {t} WHERE {t}.id = {u}.x{ret}")
    elif kind == 3:
        s.add(f"WITH g AS (SELECT a, max(c) AS m FROM {t} GROUP BY a) UPDATE {u} SET z = g.m FROM g WHERE g.a = {u}.x{ret}")
    elif kind == 4:
        s.add(f"UPDATE {t} SET a = o.a + 1 FROM {t} AS o WHERE o.id = {t}.id + 1{ret}")
    elif kind == 5:
        s.add(f"UPDATE {t} SET c = {u}.z FROM {t} AS o LEFT JOIN {u} ON {u}.id = o.a WHERE o.id = {t}.id AND {tcond(s, 'o')}{ret}")
    elif kind == 6:
        # several matches for a row, all setting the same values: each row changes once
        s.add(f"UPDATE {t} SET c = {rng.choice(['1.5', 'NULL', 'c + 1'])} FROM {u} WHERE {u}.x = {t}.a{ret}")
    elif kind == 7:
        s.add(f"UPDATE {act}{u} SET x = {t}.a FROM {t} WHERE {t}.id = {u}.id{ret}")
    elif kind == 8:
        s.add(f"UPDATE {t} SET a = k.one + {t}.id FROM {u}, (SELECT 1 AS one) AS k WHERE {u}.id = {t}.id{ret}")
    elif kind == 9:
        s.add(f"UPDATE {u} AS v SET x = v.x + {t}.id FROM {t} WHERE {t}.b = v.y{ret}")
    elif kind == 10:
        s.add(f"UPDATE {t} SET a = ?1 FROM {u} WHERE {u}.id = {t}.id AND {u}.x > ?2{ret}", [rng.choice(INTS), rng.choice([0, 1, 2])])
    else:
        s.add(rng.choice([
            f"UPDATE {t} SET a = 1 FROM {t} WHERE 1",
            f"UPDATE {t} AS q SET a = 1 FROM {t} AS q WHERE 1",
            f"UPDATE {t} SET a = 1 FROM {u} WHERE {u}.id = {t}.id RETURNING {u}.x",
            f"UPDATE {t} SET a = nope.x FROM {u}",
            f"UPDATE {t} SET a = 1 FROM nope WHERE 1",
            f"UPDATE {t} SET nope = 1 FROM {u}",
            f"UPDATE {t} SET a = {u}.y FROM {u} WHERE {u}.id = {t}.id AND {u}.y = 'abc'",
            f"UPDATE {t} SET a = x FROM {u} WHERE {u}.id = {t}.id",
            f"UPDATE {t} SET a = {t}.id FROM {u} AS {t}",
        ]))


# --- UPDATE OR ... ---------------------------------------------------------------------------

def f_update_or(s):
    t, u = s.t, s.u
    act = rng.choice(OR_ACTIONS[2:])
    ret = returning()
    kind = rng.randint(0, 6)
    cond = rng.choice([tcond(s), "1", f"id > {rng.randint(1, 5)}", f"id < {rng.randint(3, 9)}"])
    if kind <= 2:
        val = rng.choice([
            f"'k' || (id % {rng.randint(2, 4)})",
            "upper(b)",
            "NULL",
            "CAST(a AS TEXT)",
            f"(SELECT y FROM {u} WHERE {u}.id = {t}.id)",
            "b || ''",
            f"'k{rng.randint(0, 1)}'",
        ])
        s.add(f"UPDATE {act}{t} SET b = {val} WHERE {cond}{ret}")
    elif kind == 3:
        s.add(f"UPDATE {act}{u} SET x = {rng.choice(['NULL', 'CASE WHEN id % 2 = 0 THEN NULL ELSE x + 1 END', 'x - 1'])} WHERE {ucond(s)}{ret}")
    elif kind == 4:
        s.add(f"UPDATE {act}{t} SET a = {rng.choice([chr(39) + 'text' + chr(39), 'CASE WHEN id = 3 THEN 1.5 ELSE a END', 'a + 1'])} WHERE {cond}{ret}")
    elif kind == 5:
        s.add(f"UPDATE {act}{t} SET b = {rng.choice(['b', 'NULL', chr(39) + 'k0' + chr(39)])}, a = a + 1 WHERE id = {rng.randint(1, 8)}{ret}")
    else:
        s.add(f"UPDATE {act}{t} SET id = {rng.randint(1, 12)} WHERE id = {rng.randint(1, 12)}{ret}")


# --- CREATE TABLE ... AS ---------------------------------------------------------------------

CTAS_SELECTS = [
    "SELECT * FROM {t} ORDER BY id",
    "SELECT id AS k, a, b FROM {t} WHERE {tc} ORDER BY id",
    "SELECT a, a, b AS a, c AS A FROM {t} ORDER BY id",
    "SELECT a + 1, b || 'x', c * 2 FROM {t} ORDER BY id",
    "SELECT x, count(*) AS n, sum(z) AS sz, max(y) AS my FROM {u} GROUP BY x ORDER BY x",
    "SELECT {t}.id, {u}.y FROM {t} JOIN {u} ON {u}.id = {t}.a ORDER BY {t}.id",
    "SELECT * FROM {t}, {u} WHERE {u}.id < 3 ORDER BY {t}.id, {u}.id",
    "WITH k AS (SELECT a AS v, c FROM {t} WHERE {tc}) SELECT * FROM k ORDER BY v, c",
    "SELECT k.v, k.w FROM (SELECT a AS v, b AS w FROM {t}) AS k ORDER BY k.v, k.w",
    "SELECT 1 AS one, 'two' AS two, NULL AS three, 2.5 AS four",
    "SELECT * FROM {t} WHERE 0",
    "SELECT CAST(a AS TEXT) AS at, CAST(c AS INTEGER) AS ci FROM {t} ORDER BY id",
    "SELECT [true], \"false\", 3 FROM {t} WHERE id = 1",
    "SELECT y FROM {u} ORDER BY id LIMIT 2",
    "SELECT count(*), avg(c), max(b) FROM {t}",
    "SELECT ?1 AS p, ?2 AS q",
]


def f_ctas(s):
    t, u = s.t, s.u
    # a name whose slot is free, or one a table has (an error in both engines)
    names = [n for n in s.free if s.slots[n] is None and not s.exists(n)] + [n for n in s.tables() if rng.random() < 0.1]
    if not names:
        names = [t]
    name = rng.choice(names)
    q = rng.choice(CTAS_SELECTS).format(t=t, u=u, tc=tcond(s))
    params = [rng.choice(INTS[1:]), rng.choice(TEXTS[1:])] if "?1" in q else None
    ine = "IF NOT EXISTS " if rng.random() < 0.15 else ""
    if s.add(f"CREATE TABLE {ine}{name} AS {q}", params) and name in s.slots and s.slots[name] is None and s.exists(name):
        s.slots[name] = name
        s.add(f"SELECT * FROM {name} ORDER BY rowid", ordered=True)
        types = ", ".join(f'typeof("{c}")' for c in s.cols(name))
        s.add(f"SELECT {types} FROM {name} ORDER BY rowid", ordered=True)
        if rng.random() < 0.3:
            s.add(f"INSERT INTO {name} SELECT * FROM {name} ORDER BY rowid")
            s.add(f"SELECT rowid, * FROM {name} ORDER BY rowid", ordered=True)


# --- ALTER TABLE -----------------------------------------------------------------------------

def new_name(s):
    return rng.choice([n for n in s.free if not s.exists(n)] + [f"q{s.i}", f"Q{s.i}r", f"r{s.i}"])


def f_alter(s):
    t, u, w = s.t, s.u, s.w
    kind = rng.randint(0, 9)
    made = s.made()
    if kind == 0 and made:
        x = rng.choice(made)
        y = rng.choice([new_name(s), new_name(s), t, x, x.upper(), w + "_s"])
        if s.add(f"ALTER TABLE {x} RENAME TO {y}") and y.lower() != x.lower():
            s.renamed(x, y)
            s.add(f"SELECT * FROM {y} ORDER BY rowid", ordered=True)
    elif kind == 1:
        # the base tables round trip, so the other forms find them
        x = rng.choice([t, u, w])
        y = f"{x}x"
        s.add(f"ALTER TABLE {x} RENAME TO {y}")
        if x == u:
            s.add(f"INSERT INTO {y} (x) VALUES ({rng.randint(0, 5)}) RETURNING id")
        s.add(f"SELECT * FROM {y} ORDER BY rowid", ordered=True)
        s.add(f"SELECT count(*) FROM {x}")
        s.add(f"ALTER TABLE {y} RENAME TO {x}")
    elif kind == 2:
        col = rng.choice(["a", "b", "c"])
        new = rng.choice([col + "2", col.upper()])
        kw = rng.choice(["COLUMN ", ""])
        s.add(f"ALTER TABLE {t} RENAME {kw}{col} TO {new}")
        s.add(f"SELECT {new}, id FROM {t} ORDER BY id", ordered=True)
        if col == "b":
            s.add(f"INSERT INTO {t} ({new}) SELECT {new} FROM {t} WHERE {new} IS NOT NULL ORDER BY id LIMIT 1")
        s.add(f"SELECT * FROM {t} ORDER BY id", ordered=True)
        s.add(f"ALTER TABLE {t} RENAME {new} TO {col}")
    elif kind == 3:
        tbl = rng.choice(made + [w, w]) if made else w
        cols = s.cols(tbl)
        if not cols:
            return
        c = rng.choice(cols)
        new = rng.choice([c + "n", c.upper(), rng.choice(cols), "rowid", "nope", f"k{rng.randint(0, 3)}"])
        src = rng.choice([c, c, "nope", "rowid"])
        s.add(f"ALTER TABLE {tbl} RENAME {rng.choice(['COLUMN ', ''])}{src} TO {new}")
        s.add(f"SELECT * FROM {tbl} ORDER BY rowid", ordered=True)
    elif kind in (4, 5):
        tbl = rng.choice(made + [w, w]) if made else w
        cols = s.cols(tbl)
        if not cols:
            return
        c = rng.choice(cols + ["nope", "rowid"])
        s.add(f"ALTER TABLE {tbl} DROP {rng.choice(['COLUMN ', ''])}{c}")
        s.add(f"SELECT * FROM {tbl} ORDER BY rowid", ordered=True)
    elif kind == 6:
        tbl = rng.choice(made + [w]) if made else w
        n = f"k{rng.randint(0, 5)}"
        ty = rng.choice(["INTEGER DEFAULT 7", "TEXT DEFAULT 'd'", "REAL", "INTEGER NOT NULL DEFAULT 1"])
        s.add(f"ALTER TABLE {tbl} ADD COLUMN {n} {ty}")
        s.add(f"SELECT * FROM {tbl} ORDER BY rowid", ordered=True)
    elif kind == 7:
        s.add(rng.choice([
            f"ALTER TABLE {t} DROP COLUMN id",
            f"ALTER TABLE {t} DROP COLUMN b",
            f"ALTER TABLE {u} DROP COLUMN id",
            f"ALTER TABLE {u} DROP id",
            f"ALTER TABLE nope DROP COLUMN a",
            f"ALTER TABLE nope RENAME TO x{s.i}",
            f"ALTER TABLE {t} RENAME TO {u}",
            f"ALTER TABLE {t} RENAME TO {t.upper()}",
            f"ALTER TABLE {t} RENAME nope TO a2",
            f"ALTER TABLE {t} RENAME a TO b",
            f"ALTER TABLE {t} RENAME a TO B",
            f"ALTER TABLE {t} RENAME rowid TO r",
            f"ALTER TABLE {t} RENAME COLUMN a",
            f"ALTER TABLE {t} DROP COLUMN",
        ]))
    elif kind == 8 and made:
        x = rng.choice(made)
        if s.add(f"DROP TABLE {x}"):
            s.dropped(x)
    else:
        # a UNIQUE column is refused, and an index's column, until the index goes
        tbl = rng.choice(made) if made else None
        if tbl:
            cols = s.cols(tbl)
            if len(cols) >= 2:
                c = rng.choice(cols)
                how = rng.choice(["index", "unique"])
                if how == "index":
                    s.add(f'CREATE INDEX {tbl}_i ON {tbl} ("{c}")')
                    s.add(f'ALTER TABLE {tbl} DROP COLUMN "{c}"')
                    s.add(f"DROP INDEX {tbl}_i")
                else:
                    s.add(f'CREATE UNIQUE INDEX {tbl}_u ON {tbl} ("{c}")')
                    s.add(f'ALTER TABLE {tbl} DROP COLUMN "{c}"')
                    s.add(f'ALTER TABLE {tbl} RENAME "{c}" TO "{c}_r"')
                    s.add(f'INSERT INTO {tbl} ("{c}_r") SELECT "{c}_r" FROM {tbl} WHERE "{c}_r" IS NOT NULL ORDER BY rowid LIMIT 1')
                    s.add(f"DROP INDEX {tbl}_u")
                s.add(f"SELECT * FROM {tbl} ORDER BY rowid", ordered=True)


# --- AUTOINCREMENT ---------------------------------------------------------------------------

def f_autoinc(s):
    u = s.u
    kind = rng.randint(0, 9)
    if kind == 0:
        s.add(f"INSERT INTO {u} (x, y) VALUES (?, ?) RETURNING id", [rng.choice(INTS[1:]), rng.choice(TEXTS)])
    elif kind == 1:
        s.add(f"DELETE FROM {u} WHERE id = (SELECT max(id) FROM {u})")
        s.add(f"INSERT INTO {u} (x) VALUES ({rng.randint(0, 5)}) RETURNING id")
    elif kind == 2:
        top = s.con.execute(f"SELECT coalesce(max(id), 0) FROM {u}").fetchone()[0]
        s.add(f"INSERT INTO {u} (id, x) VALUES (?, 1)", [top + rng.choice([1, 5, 50])])
        if rng.random() < 0.6:
            s.add(f"DELETE FROM {u} WHERE id = (SELECT max(id) FROM {u})")
        s.add(f"INSERT INTO {u} (x) VALUES (2) RETURNING id")
    elif kind == 3:
        top = s.con.execute(f"SELECT coalesce(max(id), 0) FROM {u}").fetchone()[0]
        big = top + rng.choice([10, 30])
        # a row OR IGNORE or DO NOTHING skips still takes its id
        s.add(rng.choice([
            f"INSERT OR IGNORE INTO {u} (id, x) VALUES ({big}, NULL)",
            f"INSERT INTO {u} (id, x) VALUES ({big}, NULL)",
            f"INSERT OR IGNORE INTO {u} (id, x) VALUES ({big}, 1), ({big}, 2)",
            f"INSERT INTO {u} (id, x) VALUES ({big}, 1), ({big}, 2)",
            f"INSERT INTO {u} (id, x) VALUES ({big}, 1), (1, 2) ON CONFLICT DO NOTHING",
            f"INSERT INTO {u} (id, x) VALUES ({big}, 1), ({big}, 2) ON CONFLICT DO UPDATE SET x = excluded.x + 10",
            f"INSERT OR FAIL INTO {u} (id, x) VALUES ({big}, 1), ({big + 1}, NULL), ({big + 2}, 3)",
            f"INSERT OR REPLACE INTO {u} (id, x) VALUES ({big}, NULL)",
        ]))
        s.add(f"DELETE FROM {u} WHERE id >= {big}")
        s.add(f"INSERT INTO {u} (x) VALUES (3) RETURNING id")
    elif kind == 4:
        s.add(f"UPDATE {u} SET id = id + {rng.choice([5, 100])} WHERE id = (SELECT max(id) FROM {u})")
        s.add(f"INSERT INTO {u} (x) VALUES (4) RETURNING id")
    elif kind == 5:
        s.add(f"DELETE FROM {u}")
        s.add(f"INSERT INTO {u} (x, y) VALUES (5, 'after'), (6, NULL) RETURNING id, x")
    elif kind == 6:
        s.add(f"INSERT INTO {u} (x) SELECT a FROM {s.t} WHERE a IS NOT NULL ORDER BY id LIMIT 3 RETURNING id")
    elif kind == 7:
        s.add(f"SELECT max(id), count(*) FROM {u}")
    elif kind == 8:
        # a statement that fails gives back the ids it took
        s.add(f"INSERT INTO {u} (x) VALUES (1), (2), (NULL)")
        s.add(f"INSERT INTO {u} (x) VALUES (7) RETURNING id")
    else:
        if rng.random() < 0.3:
            s.add(f"DROP TABLE {u}")
            s.add(f"CREATE TABLE {u} (id INTEGER PRIMARY KEY AUTOINCREMENT, x INTEGER NOT NULL DEFAULT 0, y TEXT, z REAL) STRICT")
            s.add(f"INSERT INTO {u} (x) VALUES (8), (9) RETURNING id")
        else:
            s.add(f"INSERT INTO {u} DEFAULT VALUES RETURNING *")


# --- result column aliases in subqueries -----------------------------------------------------

def f_alias(s):
    t, u = s.t, s.u
    s.add(rng.choice([
        f"SELECT a + 1 AS k FROM {t} ORDER BY (SELECT k), id",
        f"SELECT a + 1 AS k, id FROM {t} ORDER BY (SELECT k) DESC, id",
        f"SELECT a AS k, count(*) AS n FROM {t} GROUP BY a HAVING (SELECT n) >= {rng.randint(1, 2)} ORDER BY a",
        f"SELECT a AS k, count(*) AS n FROM {t} GROUP BY a HAVING (SELECT n FROM {u} WHERE {u}.id = 1) > 1 ORDER BY a",
        f"SELECT a AS k FROM {t} ORDER BY (SELECT k + id), id",
        f"SELECT a + 1 AS id FROM {t} ORDER BY (SELECT id), a",
        f"SELECT b AS k FROM {t} ORDER BY (SELECT (SELECT k)), id",
        f"SELECT a AS k FROM {t} ORDER BY EXISTS (SELECT 1 FROM {u} WHERE {u}.x = k), id",
        f"SELECT a AS k FROM {t} ORDER BY (SELECT count(*) FROM {u} WHERE {u}.x = k), id",
        f"SELECT a AS x FROM {t} ORDER BY (SELECT x FROM {u} WHERE {u}.id = 1), id",
        f"SELECT a AS k, (SELECT k) FROM {t}",
        f"SELECT a % 2 AS k, count(*) FROM {t} GROUP BY (SELECT k) ORDER BY 1",
        f"SELECT a AS k, sum(c) AS sc FROM {t} GROUP BY a ORDER BY (SELECT sc), a",
        f"SELECT a AS k FROM {t} ORDER BY k IN (SELECT x FROM {u}), id",
        f"SELECT a AS k FROM {t} ORDER BY (SELECT k) IS NULL, (SELECT k), id",
    ]), ordered=True)


FORMS = [(f_insert_select, 16), (f_update_from, 12), (f_update_or, 10), (f_ctas, 8), (f_alter, 12), (f_autoinc, 10), (f_alias, 5)]


def check_state(s):
    for n in [s.t, s.u, s.w] + s.made():
        if s.exists(n):
            # rowid of a table with an INTEGER PRIMARY KEY takes that column's name in SQLite
            cols = "*" if n in (s.t, s.u) else "rowid, *"
            s.add(f"SELECT {cols} FROM {n} ORDER BY rowid", ordered=True)


def fixed(s):
    """Hand-picked forms: AUTOINCREMENT's declarations and refusals, CREATE TABLE ... AS
    names, and OR FAIL keeping the rows before it."""
    t, u = s.t, s.u
    c, d, e = s.free
    for sql, params in [
        (f"CREATE TABLE {c} (id INT PRIMARY KEY AUTOINCREMENT)", None),
        (f"CREATE TABLE {c} (id INTEGER PRIMARY KEY DESC AUTOINCREMENT)", None),
        (f"CREATE TABLE {c} (id TEXT PRIMARY KEY AUTOINCREMENT)", None),
        (f"CREATE TABLE {c} (id INTEGER AUTOINCREMENT)", None),
        (f"CREATE TABLE {c} (id INTEGER, k INTEGER, PRIMARY KEY (id, k AUTOINCREMENT))", None),
        (f"CREATE TABLE {c} (id INTEGER PRIMARY KEY AUTOINCREMENT AUTOINCREMENT)", None),
        (f"CREATE TABLE {c} (id INTEGER, v TEXT, PRIMARY KEY (id DESC AUTOINCREMENT)) STRICT", None),
        (f"INSERT INTO {c} (v) VALUES ('a'), ('b') RETURNING id", None),
        (f"DELETE FROM {c} WHERE id = 2", None),
        (f"INSERT INTO {c} (v) VALUES ('c') RETURNING id", None),
        (f"ALTER TABLE {c} ADD COLUMN w INTEGER", None),
        (f"ALTER TABLE {c} DROP COLUMN v", None),
        (f"ALTER TABLE {c} RENAME COLUMN w TO ww", None),
        (f"DELETE FROM {c}", None),
        (f"INSERT INTO {c} (ww) VALUES (1) RETURNING id", None),
        (f"DROP TABLE {c}", None),
        (f"CREATE TABLE {c} (id INTEGER PRIMARY KEY AUTOINCREMENT UNIQUE NOT NULL, v TEXT DEFAULT 'q')", None),
        (f"INSERT INTO {c} DEFAULT VALUES RETURNING *", None),
        (f"INSERT INTO {c} (id) VALUES (40)", None),
        (f"DELETE FROM {c} WHERE id = 40", None),
        (f"INSERT INTO {c} DEFAULT VALUES RETURNING *", None),
        (f"DROP TABLE {c}", None),
        (f"CREATE TABLE {c} (id INTEGER PRIMARY KEY, a INTEGER NOT NULL DEFAULT 3, b TEXT UNIQUE NOT NULL) STRICT", None),
        (f"INSERT OR FAIL INTO {c} (b) VALUES ('p'), ('q'), ('p'), ('r')", None),
        (f"INSERT OR FAIL INTO {c} (a, b) VALUES (1, 's'), ('x', 't')", None),
        (f"INSERT OR FAIL INTO {c} (a, b) VALUES (1, 's'), (NULL, 't')", None),
        (f"INSERT OR REPLACE INTO {c} (a, b) VALUES (NULL, 'u') RETURNING *", None),
        (f"INSERT OR REPLACE INTO {c} (a, b) VALUES (1, NULL)", None),
        (f"UPDATE OR FAIL {c} SET b = 'k' || (id % 2) RETURNING id", None),
        (f"UPDATE OR FAIL {c} SET a = CASE WHEN id = 3 THEN NULL ELSE a + 10 END", None),
        (f"UPDATE OR FAIL {c} SET a = CASE WHEN id = 3 THEN 'x' ELSE a + 10 END", None),
        (f"UPDATE OR REPLACE {c} SET a = NULL WHERE id = 1 RETURNING *", None),
        (f"UPDATE OR REPLACE {c} SET b = NULL WHERE id = 1", None),
        (f"UPDATE OR IGNORE {c} SET a = NULL RETURNING id", None),
        (f"UPDATE OR REPLACE {c} SET b = 'q' WHERE id = 1 RETURNING *", None),
        (f"UPDATE OR REPLACE {c} SET id = 2 WHERE id = 1 RETURNING *", None),
        (f"UPDATE OR IGNORE {c} SET id = 3 WHERE id = 2", None),
        (f"UPDATE OR IGNORE {c} SET id = NULL WHERE id = 2", None),
        (f"SELECT * FROM {c} ORDER BY id", None),
        (f"DROP TABLE {c}", None),
        (f"CREATE TABLE {c} AS SELECT a, A, a AS \"a:1\", b AS \"A:1\" FROM {t} ORDER BY id", None),
        (f"SELECT * FROM {c} ORDER BY rowid", None),
        (f"ALTER TABLE {c} RENAME \"a:1\" TO z", None),
        (f"ALTER TABLE {c} DROP COLUMN \"A:2\"", None),
        (f"SELECT * FROM {c} ORDER BY rowid", None),
        (f"CREATE TABLE IF NOT EXISTS {c} AS SELECT nope FROM nope", None),
        (f"CREATE TABLE {c} AS SELECT 1", None),
        (f"DROP TABLE {c}", None),
        (f"CREATE TABLE {c} (a) AS SELECT 1", None),
        (f"CREATE TABLE {c} AS SELECT nope FROM {t}", None),
        (f"SELECT count(*) FROM {c}", None),
        (f"CREATE TABLE {c} AS WITH k(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM k WHERE n < 5) SELECT n, n * 1.5 AS h, 'v' || n AS s FROM k ORDER BY n DESC", None),
        (f"SELECT rowid, * FROM {c} ORDER BY rowid", None),
        (f"ALTER TABLE {c} DROP COLUMN n", None),
        (f"ALTER TABLE {c} DROP COLUMN h", None),
        (f"ALTER TABLE {c} DROP COLUMN s", None),
        (f"SELECT rowid, * FROM {c} ORDER BY rowid", None),
        (f"ALTER TABLE {c} RENAME TO {d}", None),
        (f"SELECT * FROM {d}", None),
        (f"SELECT * FROM {c}", None),
        (f"ALTER TABLE {d} RENAME TO {u}", None),
        (f"ALTER TABLE {d} RENAME TO {d}", None),
        (f"DROP TABLE {d}", None),
        (f"CREATE TABLE {e} (k INTEGER UNIQUE, m TEXT, n INTEGER, UNIQUE (m), UNIQUE (m, n)) STRICT", None),
        (f"ALTER TABLE {e} DROP COLUMN k", None),
        (f"ALTER TABLE {e} DROP COLUMN m", None),
        (f"ALTER TABLE {e} DROP COLUMN n", None),
        (f"ALTER TABLE {e} RENAME m TO mm", None),
        (f"INSERT INTO {e} (k, mm, n) VALUES (1, 'a', 1), (2, 'a', 2)", None),
        (f"INSERT INTO {e} (k, mm, n) VALUES (1, 'b', 1)", None),
        (f"SELECT * FROM {e} ORDER BY rowid", None),
        (f"DROP TABLE {e}", None),
        (f"CREATE TABLE {e} (k TEXT PRIMARY KEY, v INTEGER)", None),
        (f"ALTER TABLE {e} DROP COLUMN v", None),
        (f"ALTER TABLE {e} DROP COLUMN k", None),
        (f"DROP TABLE {e}", None),
        (f"INSERT INTO {t} (a, b) SELECT x, y FROM {u} JOIN {t} ON 1 ON CONFLICT DO NOTHING", None),
        (f"INSERT INTO {t} (a, b) SELECT x, y FROM {u} AS q ON CONFLICT DO NOTHING", None),
        (f"INSERT INTO {t} (a) SELECT x FROM {u} WHERE x > 100 ORDER BY id ON CONFLICT DO NOTHING RETURNING *", None),
        (f"INSERT INTO {t} (a, b) SELECT 1, 'once' ON CONFLICT (b) DO UPDATE SET a = a + 1 RETURNING a", None),
        (f"INSERT INTO {t} (a, b) SELECT 1, 'once' ON CONFLICT (b) DO UPDATE SET a = a + 1 RETURNING a", None),
    ]:
        s.add(sql, params, sql.startswith("SELECT") and "ORDER BY" in sql)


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
                if n % 15 == 14:
                    check_state(s)
        check_state(s)
        total += len(s.results)
        tables = [s.t, s.u, s.w] + s.free
        corpus.append({"schema": i, "tables": tables, "results": s.results})
        write_luau(OUT, i, "write_gen.py", tables, s.stmts)
    errors = write_json(OUT, corpus)
    print(f"{SCHEMAS + 1} schemas, {total} statements ({errors} errors in SQLite), SQLite {sqlite3.sqlite_version}")


main()
