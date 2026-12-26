"""SQLite oracle for sql's CHECK constraints: on columns and tables, named and not, over
values after defaults and type conversion, tested by INSERT, INSERT ... SELECT, upserts,
UPDATE, and UPDATE ... FROM under each OR mode, in and out of transactions, together with
NOT NULL, UNIQUE, and row id conflicts; kept and rewritten by ALTER TABLE; and refused by
CREATE TABLE. Writes the same corpus format as gen.py.

usage: python -I check_gen.py <out dir> [schemas] [forms per schema] [seed]

Each statement runs on SQLite as it is made. The hard cases are counted from SQLite's
answers, and the generator fails when one of them never came up. Left out, as they differ on
purpose: a CHECK that calls random() or reads the clock, which only sql refuses, and a check
without a name whose text starts with a quoted name, also after a rename, as SQLite's message
then has only that name.
"""
import os
import random
import re
import sqlite3
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from corpus import lit, result, write_json, write_luau  # noqa: E402

OUT = sys.argv[1]
SCHEMAS = int(sys.argv[2]) if len(sys.argv) > 2 else 8
PER = int(sys.argv[3]) if len(sys.argv) > 3 else 150
SEED = int(sys.argv[4]) if len(sys.argv) > 4 else 1
rng = random.Random(SEED)

ACTIONS = ["", "OR ABORT ", "OR FAIL ", "OR IGNORE ", "OR REPLACE ", "OR ROLLBACK "]
KINDS = {"CHECK": "CHECK constraint failed", "NOT NULL": "NOT NULL constraint failed", "UNIQUE": "UNIQUE constraint failed"}
# how often each hard case came up
hard = {}
for act in ACTIONS:
    for kind in KINDS:
        hard[f"INSERT {act}{kind}"] = 0
        hard[f"UPDATE {act}{kind}"] = 0
    hard[f"upsert {act}CHECK on the new row"] = 0
    hard[f"upsert {act}CHECK on the changed row"] = 0
for name in [
    "two constraints broken at once", "a type and a CHECK broken at once",
    "OR ROLLBACK ends a transaction", "OR FAIL keeps rows", "NULL passes", "RENAME COLUMN", "RENAME COLUMN quoted", "RENAME TO",
    "DROP COLUMN with its CHECK", "DROP COLUMN refused", "ADD COLUMN with a CHECK", "ADD COLUMN refused by a row",
    "CREATE TABLE refused", "DROP TABLE",
]:
    hard[name] = 0

INTS = [None, -3, -1, 0, 1, 1, 2, 2, 3, 4, 5, 7, 9, 20, 60, 120, "4", 2.0]
TEXTS = [None, "", "x", "a", "k1", "k2", "abc", "5", "50", "k-long-text", 12]
REALS = [None, -1.5, 0, 0.5, 1.0, 2.5, 7, 45.5, 60.0, "3.5"]
DS = [1, 1, 2, 3, 4, 5, 0, None]

# checks of t (id, a, b, c, d); T is the table's own name
CHECKS = [
    "a >= 0", "a < 100", "0 <= a", "b <> 'x'", "length(b) < 6", "c > a OR c IS NULL", "a + d < 50", "d IN (1, 2, 3, 5)",
    "id < 500", "rowid < 400", "a BETWEEN -2 AND 50", "b LIKE 'k%' OR b IS NULL OR length(b) < 4", "a", "b",
    "CASE WHEN a IS NULL THEN d > 0 ELSE a <> 7 END", "NOT (a = 3 AND d = 2)", "coalesce(a, 1) > 0", "T.a <> 9",
    "b GLOB '*[a-z0-9]*'", "c < '50'", "b < 5", "a / 2 < 20 /* half */", "abs(a) < 60", "iif(d = 1, c < 40, 1)", "1",
    "typeof(b) = 'text' OR b IS NULL", "d", "a <> d", "(a > 0) = (c > 0)", "T.id <> a", "b || 'q' <> 'xq'", "a IS NOT 5",
    "A < 90 AND -- both\n  D < 9", "min(a, d) < 5", "nullif(a, 4)",
]


class Schema:
    """t (id, a, b, c, d) and u (p, q, r), with a PRIMARY KEY on p or a UNIQUE on q and r, each
    with checks; w, whose columns and checks ALTER changes; and the free name z."""

    def __init__(self, i):
        self.i = i
        self.t, self.u, self.w, self.z = f"t{i}", f"u{i}", f"w{i}", f"z{i}"
        self.con = sqlite3.connect(":memory:", isolation_level=None)
        self.stmts = []
        self.results = []

    def add(self, sql, params=None, ordered=False):
        r = result(self.con, sql, params, ordered, not sql.startswith(("ALTER", "CREATE", "DROP")))
        self.stmts.append((sql, params, ordered))
        self.results.append(r)
        return r

    def would(self, sql, params=None):
        """The error a statement would have now, or None, tried on a copy."""
        copy = sqlite3.connect(":memory:", isolation_level=None)
        copy.deserialize(self.con.serialize())
        try:
            copy.execute(sql, params if params is not None else ()).fetchall()
        except sqlite3.Error as e:
            return str(e)
        finally:
            copy.close()
        return None

    def quoted_in_check(self, name, column):
        """Whether a CHECK of the table has the column in quotes with no table before it, found
        by renaming it on a copy, which keeps the quotes. SQLite reads such a name as a string
        once the column is gone, and sql never does."""
        copy = sqlite3.connect(":memory:", isolation_level=None)
        copy.deserialize(self.con.serialize())
        copy.execute(f"ALTER TABLE {ident(name)} RENAME COLUMN {ident(column)} TO zq")
        sql = copy.execute("SELECT sql FROM sqlite_master WHERE type = 'table' AND name = ?", [name]).fetchone()[0]
        copy.close()
        return re.search(r'(?<!\.)"zq"(?! (?:INTEGER|TEXT|REAL))', sql) is not None

    def rows(self, name):
        return self.con.execute(f"SELECT count(*) FROM {name}").fetchone()[0]

    def change(self, verb, act, rest, params=None, ordered=False, upsert=False):
        """An INSERT or UPDATE under an OR mode, with its hard cases counted: under OR IGNORE
        and OR REPLACE, by the error the statement would have without the mode."""
        had = self.con.in_transaction
        plain = f"{verb} {rest}"
        why = self.would(plain, params) if act in ("OR IGNORE ", "OR REPLACE ") else None
        r = self.add(f"{verb} {act}{rest}", params, ordered)
        why = why or r.get("error")
        for kind, text in KINDS.items():
            if why and why.startswith(text) and not upsert:
                hard[f"{verb} {act}{kind}"] += 1
        if act == "OR ROLLBACK " and had and not self.con.in_transaction:
            hard["OR ROLLBACK ends a transaction"] += 1
        return r

    def upsert(self, act, head, do):
        # an upsert that breaks a CHECK with DO NOTHING breaks it on the new row
        new = self.would(f"INSERT {head}DO NOTHING")
        r = self.change("INSERT", act, head + do, upsert=True)
        broken = "CHECK constraint failed"
        if new and new.startswith(broken):
            hard[f"upsert {act}CHECK on the new row"] += 1
        elif not r["ok"] and r["error"].startswith(broken):
            hard[f"upsert {act}CHECK on the changed row"] += 1

    def checks(self, table, pool, n):
        out = []
        for c in rng.sample(pool, n):
            name = rng.choice(["", "", f"CONSTRAINT c_{len(out)} ", 'CONSTRAINT "odd name" ', "CONSTRAINT 'str' "])
            out.append(f"{name}CHECK ({rng.choice(['', ' '])}{c.replace('T.', table + '.')}{rng.choice(['', '  '])})")
        return out

    def setup(self):
        t, u, i = self.t, self.u, self.i
        cs = self.checks(t, CHECKS, rng.randint(2, 4))
        cut = rng.randint(0, len(cs))
        # a comment that runs to the end of its line can't be the last thing before a parenthesis
        cols = [
            "id INTEGER PRIMARY KEY" + (" AUTOINCREMENT" if i % 2 else ""),
            "a INTEGER" + (" UNIQUE" if i % 3 else ""), "b TEXT", "c REAL DEFAULT 1", "d INTEGER NOT NULL DEFAULT 1",
        ]
        for c in cs[:cut]:
            cols[rng.randint(1, 4)] += " " + c
        assert self.add(f"CREATE TABLE {t} ({', '.join(cols + cs[cut:])}) STRICT")["ok"]
        if i % 3 == 0:
            self.add(f"CREATE UNIQUE INDEX {t}_a ON {t} (a)")
        pk, unique = (" PRIMARY KEY" if i % 2 else " NOT NULL"), ("UNIQUE (q, r), " if i % 3 else "")
        assert self.add(
            f"CREATE TABLE {u} (p TEXT{pk} CHECK (length(p) > 0), q INTEGER DEFAULT 3, r TEXT CONSTRAINT r_ok NOT NULL "
            f"CHECK (r <> 'x'), {unique}CONSTRAINT pair CHECK (q <> 7 OR r = 'k1') CHECK (q < 100)) STRICT"
        )["ok"]
        for n in range(30):
            if self.rows(t) >= 8:
                break
            self.add(f"INSERT OR IGNORE INTO {t} (a, b, c, d) VALUES (?, ?, ?, ?)", self.row())
        for n in range(6):
            self.add(f"INSERT OR IGNORE INTO {u} VALUES (?, ?, ?)", self.urow())

    def row(self):
        return [rng.choice(INTS), rng.choice(TEXTS), rng.choice(REALS), rng.choice(DS)]

    def urow(self):
        return [rng.choice(["a", "b", "c", "d", "e", "", None]), rng.choice([None, 1, 2, 3, 7, 120]), rng.choice(["k1", "k2", "x", None])]


def values(rows):
    return ", ".join("(" + ", ".join(lit(v) for v in row) + ")" for row in rows)


def returning():
    return rng.choice(["", "", "", " RETURNING *", " RETURNING id, a"])


def cond(s):
    # on columns with no index, so that both engines change the rows in the same order
    return rng.choice([f"id > {rng.randint(0, 9)}", f"id = {rng.randint(1, 12)}", "d > 1", "c IS NOT NULL", "id % 2 = 0", "1", "1"])


def f_insert(s):
    act = rng.choice(ACTIONS)
    rows = [s.row() for _ in range(rng.choice([1, 1, 2, 3, 4]))]
    kind = rng.randint(0, 4)
    if kind == 0:
        for r in rows:
            r.insert(0, rng.choice([None, 1, 2, 3, 5, 8, 30, 450, 600]))
        s.change("INSERT", act, f"INTO {s.t} VALUES {values(rows)}{returning()}")
    elif kind == 1:
        s.change("INSERT", act, f"INTO {s.t} (a, b) VALUES {values([r[:2] for r in rows])}{returning()}")
    elif kind == 2:
        s.change("INSERT", act, f"INTO {s.t} DEFAULT VALUES{returning()}")
    else:
        before = s.rows(s.t)
        r = s.change("INSERT", act, f"INTO {s.t} (a, b, c, d) VALUES {values(rows)}{returning()}")
        if act == "OR FAIL " and not r["ok"] and s.rows(s.t) > before:
            hard["OR FAIL keeps rows"] += 1
        if r["ok"] and any(None in row[:3] for row in rows):
            hard["NULL passes"] += 1


def f_insert_u(s):
    act = rng.choice(ACTIONS)
    rows = [s.urow() for _ in range(rng.choice([1, 2, 3]))]
    s.change("INSERT", act, f"INTO {s.u} VALUES {values(rows)}{rng.choice(['', ' RETURNING *'])}")


def f_insert_select(s):
    act = rng.choice(ACTIONS)
    s.change("INSERT", act, rng.choice([
        f"INTO {s.t} (a, b, c, d) SELECT a + {rng.randint(1, 60)}, b, c, d FROM {s.t} WHERE {cond(s)} ORDER BY id{returning()}",
        f"INTO {s.t} (a, b) SELECT q * {rng.choice([1, 5, 30])}, r || p FROM {s.u} ORDER BY p, rowid{returning()}",
        f"INTO {s.u} (p, q, r) SELECT b, a, 'k' || d FROM {s.t} WHERE {cond(s)} ORDER BY id",
    ]))


def sets(s):
    return ", ".join(rng.sample([
        rng.choice([f"a = {lit(rng.choice(INTS))}", "a = a + 1", "a = a * 10", "a = 5 - a", "a = NULL", "a = a"]),
        rng.choice([f"b = {lit(rng.choice(TEXTS))}", "b = b || 'z'", "b = CASE WHEN id % 2 THEN 'x' ELSE 'k' END", "b = a"]),
        rng.choice([f"c = {lit(rng.choice(REALS))}", "c = c * 2", "c = a"]),
        rng.choice([f"d = {rng.choice([0, 1, 2, 3, 4, 9])}", "d = d + 1", "d = NULL", "d = nullif(d, 2)"]),
        rng.choice(["id = id + 300", "id = id + 1", "rowid = 2", "id = id"]),
    ], rng.choice([1, 1, 1, 2, 3])))


def f_update(s):
    act = rng.choice(ACTIONS)
    s.change("UPDATE", act, f"{s.t} SET {sets(s)} WHERE {cond(s)}{returning()}")


def f_update_u(s):
    act = rng.choice(ACTIONS)
    one = rng.choice(["q = q + 1", "q = 7", "q = 120", "q = NULL", "r = 'x'", "r = NULL", "r = 'k1'", "p = ''", "p = p || 'x'", "p = 'a'", "q = 7, r = 'k1'"])
    s.change("UPDATE", act, f"{s.u} SET {one} WHERE rowid >= {rng.randint(1, 4)}")


def f_update_from(s):
    act = rng.choice(ACTIONS)
    s.change("UPDATE", act, f"{s.t} SET a = x.n, b = 'k' FROM (SELECT p, max(q) * {rng.choice([1, 20])} AS n FROM {s.u} GROUP BY p ORDER BY p LIMIT 1) AS x WHERE {s.t}.id = {rng.randint(1, 9)}")


def f_upsert(s):
    act = rng.choice(ACTIONS)
    target = rng.choice(["(a)", "(a)", "(id)"])
    do = rng.choice([f"DO UPDATE SET {sets(s)}", "DO UPDATE SET b = excluded.b, d = excluded.d", "DO UPDATE SET a = excluded.a * 20",
                     "DO UPDATE SET b = 'x' WHERE d < 3", "DO NOTHING"])
    taken = [r[0] for r in s.con.execute(f"SELECT {target[1:-1]} FROM {s.t} WHERE a IS NOT NULL ORDER BY id")] or [1]
    rows = []
    for _ in range(rng.choice([1, 2, 3])):
        row = s.row()
        ident = None
        if rng.random() < 0.7:
            if target == "(a)":
                row[0] = rng.choice(taken)
            else:
                ident = rng.choice(taken)
        rows.append([ident] + row)
    # a row that collides with another constraint than the target's leaves the upsert to the OR
    # mode, which the other corpora leave out too
    con = s.con
    for row in rows:
        other = con.execute(
            f"SELECT 1 FROM {s.t} WHERE id = ?" if target == "(a)" else f"SELECT 1 FROM {s.t} WHERE a = ?",
            [row[0] if target == "(a)" else row[1]],
        ).fetchone()
        if other:
            return
    head = f"INTO {s.t} (id, a, b, c, d) VALUES {values(rows)} ON CONFLICT {target} "
    s.upsert(act, head, do + returning())


def f_delete(s):
    if s.rows(s.t) > 14:
        s.add(f"DELETE FROM {s.t} WHERE id % 2 = {rng.randint(0, 1)}")
    elif s.rows(s.t) < 4:
        s.add(f"INSERT OR IGNORE INTO {s.t} (a, b) VALUES (1, 'k1'), (2, 'k2'), (3, 'abc'), (4, NULL), (6, 'a')")


def f_transaction(s):
    s.add("BEGIN")
    for _ in range(rng.randint(2, 5)):
        rng.choice([f_insert, f_update, f_upsert, f_insert_u, f_update_u])(s)
        if rng.random() < 0.3:
            s.add("SAVEPOINT p")
            f_update(s)
            s.add("ROLLBACK TO p")
    s.add(rng.choice(["COMMIT", "COMMIT", "ROLLBACK"]))


# --- ALTER TABLE -----------------------------------------------------------------------------

PLAIN = ["k", "m_1", "Zed", "n2", "long_name", "x9"]
QUOTED = ['"odd name"', '"a-b"', '[in brackets]', '"say ""hi"""', '`tick`', '"order"', '"plain"']


def unquote(n):
    if n[0] == '"':
        return n[1:-1].replace('""', '"')
    return n[1:-1] if n[0] in "[`" else n


def ident(n):
    return '"' + n.replace('"', '""') + '"'


def alter(s):
    """Makes w, changes it, and tries rows on it after each change. No check starts with a
    column's or the table's name, for SQLite's message."""
    w = s.w
    pool = [
        "0 < g", "(g > h)", "abs(g) < 50", "length(j) < 6 AND W.g <> 9", "1 <> [h]", "5 > g AND \"h\"<9", "(j <> 'x')", "('q'||\"j\"<>'qx')",
        "0 = (W.\"g\"IS 3)", "3 <> h OR h=g", "coalesce(j, W.h) <> 'k'", "NOT h", "50 > G + H",
    ]
    cols = ["g INTEGER", "h INTEGER DEFAULT 2", "j TEXT", "l REAL"]
    cs = s.checks(w, [c.replace("W.", w + ".") for c in pool], 4)
    # a constraint's name goes on to the next one without a name, also past the comma after the
    # last column, so a column added there would change that name in SQLite
    if cs[2].startswith("CHECK"):
        cs[2] = "CONSTRAINT first " + cs[2]
    for c in cs[:2]:
        cols[rng.randint(0, 3)] += " " + c
    assert s.add(f"CREATE TABLE {w} ({', '.join(cols + cs[2:])}) STRICT")["ok"]
    if rng.random() < 0.5:
        s.add(f"CREATE INDEX {w}_l ON {w} (l)")
    name = w

    def names():
        return [r[1] for r in s.con.execute(f"PRAGMA table_info({ident(name)})")]

    def rows():
        have = names()
        types = [r[2] for r in s.con.execute(f"PRAGMA table_info({ident(name)})")]
        for _ in range(3):
            row = [rng.choice([1, 2, 3, 4, 6, 9, 60, None]) if ty != "TEXT" else rng.choice(["x", "a", "k", "too long", None]) for ty in types]
            s.add(f"INSERT INTO {ident(name)} ({', '.join(ident(n) for n in have)}) VALUES {values([row])}")
        c = rng.choice(have)
        s.add(f"UPDATE {ident(name)} SET {ident(c)} = {rng.choice(['1', '3', '9', '60', 'NULL'])}")
        s.add(f"SELECT rowid, * FROM {ident(name)} ORDER BY rowid", ordered=True)

    rows()
    free = PLAIN + QUOTED
    rng.shuffle(free)
    for step in range(9):
        have = names()
        kind = rng.choice(["col", "col", "add", "add", "drop", "table"])
        if kind == "col":
            new = free.pop() if free else "zz"
            r = s.add(f"ALTER TABLE {ident(name)} RENAME COLUMN {ident(rng.choice(have))} TO {new}")
            hard["RENAME COLUMN quoted" if new in QUOTED else "RENAME COLUMN"] += r["ok"]
        elif kind == "table":
            new = f"{w}_{step}"
            hard["RENAME TO"] += s.add(f"ALTER TABLE {ident(name)} RENAME TO {new}")["ok"]
            name = new
        elif kind == "drop":
            c = rng.choice(have)
            if s.quoted_in_check(name, c):
                continue
            sql = s.con.execute("SELECT sql FROM sqlite_master WHERE type = 'table' AND name = ?", [name]).fetchone()[0]
            r = s.add(f"ALTER TABLE {ident(name)} DROP COLUMN {ident(c)}")
            if not r["ok"]:
                hard["DROP COLUMN refused"] += 1
            elif s.con.execute("SELECT sql FROM sqlite_master WHERE type = 'table' AND name = ?", [name]).fetchone()[0].count("CHECK") < sql.count("CHECK"):
                hard["DROP COLUMN with its CHECK"] += 1
        else:
            other = ident(rng.choice(have))
            new = f"n_{step}"
            check = rng.choice([f"0 < {new}", f"5 > {new} OR {other} IS NULL", f"({new} IS NOT {other})", f"NOT 'x' = {new} || {other}", f"CASE WHEN {name}.{new} IS NULL THEN 1 ELSE {name}.{new} < 40 END", "zz > 1"])
            default = rng.choice(["", " DEFAULT 1", " DEFAULT 0", " DEFAULT 50"])
            r = s.add(f"ALTER TABLE {ident(name)} ADD COLUMN {new} INTEGER{default} {rng.choice(['', 'CONSTRAINT added '])}CHECK ({check})")
            if r["ok"]:
                hard["ADD COLUMN with a CHECK"] += 1
            elif r["error"] == "CHECK constraint failed":
                hard["ADD COLUMN refused by a row"] += 1
        rows()
    hard["DROP TABLE"] += s.add(f"DROP TABLE {ident(name)}")["ok"]


# --- hand-picked -----------------------------------------------------------------------------

def fixed(s):
    z = s.z

    def several(*sqls):
        for sql in sqls:
            s.add(sql, None, sql.startswith("SELECT"))

    def refused(expr):
        r = s.add(f"CREATE TABLE {z} (a INTEGER, b TEXT, CHECK ({expr})) STRICT")
        assert not r["ok"], expr
        hard["CREATE TABLE refused"] += 1

    for expr in ["(SELECT 1)", "a IN (SELECT 1)", "EXISTS (SELECT 1)", "a > ?", "a > :x", "count(*) > 0", "count(a) > 0", "max(a) > 1", "zz > 0",
                 "u.a > 0", "nofunc(a)", "a > 0 AND zz", "zz AND (SELECT 1)", "(SELECT 1) AND zz", "a > 0, 1", "", "a > 0 ORDER BY 1", "abs()", f"{z}.zz = 1"]:
        refused(expr)
    several(
        f"CREATE TABLE {z} (a INTEGER CHECK (zz > 0), a INTEGER) STRICT",
        f"CREATE TABLE {z} (a INTEGER CHECK (zz > 0), b INTEGER, UNIQUE (q)) STRICT",
        f"CREATE TABLE {z} (a INTEGER CHECK (a > 0) ON CONFLICT IGNORE) STRICT",
        f"CREATE TABLE {z} (a INTEGER CHECK a > 0) STRICT",
        f"CREATE TABLE {z} (a INTEGER, CONSTRAINT CHECK (a > 0)) STRICT",
        f"SELECT count(*) FROM {z}",
        # how far a name goes
        f"CREATE TABLE {z} (a INTEGER CONSTRAINT foo NOT NULL CHECK (a > 0), b INTEGER CHECK (b > 0), c INTEGER CONSTRAINT x CONSTRAINT 'b ar' CHECK (c > 0), CHECK (a < 10), CHECK (b < 10)) STRICT",
        *[f"INSERT INTO {z} VALUES ({v})" for v in ["0, 1, 1", "1, 0, 1", "1, 1, 0", "11, 1, 1", "1, 11, 1", "1, 1, 1", "NULL, 1, 1", "0, 0, 0", "11, 11, 0"]],
        f"DROP TABLE {z}",
        f"CREATE TABLE {z} (a INTEGER, CONSTRAINT x CHECK (a > 0) CHECK (a < 10) UNIQUE (a) CHECK (a <> 3), CHECK (a <> 5)) STRICT",
        *[f"INSERT INTO {z} VALUES ({v})" for v in ["0", "11", "3", "5", "1", "1"]],
        f"DROP TABLE {z}",
        f"CREATE TABLE {z} (a INTEGER CONSTRAINT foo, CONSTRAINT bar) STRICT",
        f"INSERT INTO {z} VALUES (1)",
        f"DROP TABLE {z}",
        # the text of a check, and a column named check
        f"CREATE TABLE {z} (\"check\" INTEGER CHECK (  0  < \"check\" /* x */ ), b TEXT, CHECK (\n b <> 'q' -- hi\n ), CHECK (((b <> 'r')))) STRICT",
        *[f"INSERT INTO {z} VALUES ({v})" for v in ["0, 'a'", "1, 'q'", "1, 'r'", "1, 'a'"]],
        f"DROP TABLE {z}",
        # constant checks, which only an INSERT tests
        f"CREATE TABLE {z} (a INTEGER, CHECK (NULL), CHECK (1.5), CHECK ('2x')) STRICT",
        f"INSERT INTO {z} VALUES (1) RETURNING *",
        f"ALTER TABLE {z} ADD COLUMN b INTEGER CHECK (0)",
        f"DELETE FROM {z}",
        f"ALTER TABLE {z} ADD COLUMN b INTEGER CHECK (0)",
        f"INSERT INTO {z} (a) VALUES (1)",
        f"INSERT OR IGNORE INTO {z} (a) VALUES (1), (2)",
        f"DROP TABLE {z}",
        # affinity, and values after conversion
        f"CREATE TABLE {z} (a INTEGER CHECK (a < '5'), b TEXT CHECK (b < 5), c REAL CHECK (typeof(c) = 'real'), d INTEGER DEFAULT 9 CHECK (typeof(d) = 'integer' AND d <> 3)) STRICT",
        *[f"INSERT INTO {z} (a, b, c) VALUES ({v}) RETURNING *" for v in ["'3', 4, 1", "'10', '4', 1", "1, '50', 1", "1, 1, NULL", "1, 1, '2'", "1, 1, 'x'"]],
        *[f"INSERT INTO {z} (a, b, c, d) VALUES ({v})" for v in ["1, 1, 1, '3'", "1, 1, 1, 3.0", "1, 1, 1, 'x'", "9, 9, 1, 'x'"]],
        f"DROP TABLE {z}",
        # an INTEGER PRIMARY KEY by both names, and row ids that AUTOINCREMENT gives out
        f"CREATE TABLE {z} (id INTEGER PRIMARY KEY AUTOINCREMENT CHECK (id < 90), b INTEGER CHECK (b > 0), CHECK (rowid <> 5)) STRICT",
        f"INSERT OR IGNORE INTO {z} (b) VALUES (1), (0), (2)",
        f"INSERT INTO {z} (b) VALUES (3) RETURNING id",
        f"INSERT INTO {z} (b) VALUES (3) RETURNING id",
        f"INSERT OR IGNORE INTO {z} (b) VALUES (3), (4) RETURNING id",
        f"INSERT OR IGNORE INTO {z} (id, b) VALUES (50, 0)",
        f"INSERT INTO {z} (b) VALUES (3) RETURNING id",
        f"INSERT OR FAIL INTO {z} (id, b) VALUES (60, 1), (70, 0)",
        f"INSERT INTO {z} (b) VALUES (3) RETURNING id",
        f"UPDATE {z} SET rowid = 95 WHERE id = 1",
        f"UPDATE {z} SET id = 5 WHERE id = 1",
        f"UPDATE {z} SET b = 9 WHERE id = 1",
        f"INSERT INTO {z} (id, b) VALUES (1, 0)",
        f"INSERT INTO {z} (id, b) VALUES (1, 1)",
        f"SELECT * FROM {z} ORDER BY id",
        f"DROP TABLE {z}",
        # dates: a check can't depend on the clock or on a time zone
        f"CREATE TABLE {z} (day TEXT CHECK (date(day) IS NOT NULL), m TEXT, CHECK (m IS NULL OR datetime('2024-01-01', m) > ''), CHECK (strftime('%Y', day) < '2030')) STRICT",
        *[f"INSERT INTO {z} VALUES ({v})" for v in ["'2024-01-01', NULL", "'now', NULL", "'subsec', NULL", "'x', NULL", "NULL, NULL", "'2024-01-01', 'localtime'",
                                                 "'2024-01-01', 'utc'", "'2024-01-01', '+1 day'", "'2031-01-01', NULL", "'2024-01-01', 'zz'"]],
        f"INSERT OR IGNORE INTO {z} VALUES ('2024-01-02', NULL), ('now', NULL)",
        f"INSERT OR FAIL INTO {z} VALUES ('2024-01-02', NULL), ('now', NULL)",
        f"UPDATE {z} SET day = 'now'",
        f"UPDATE {z} SET m = 'q'",
        f"ALTER TABLE {z} ADD COLUMN x TEXT DEFAULT 'now' CHECK (time(x) IS NOT NULL)",
        f"SELECT * FROM {z} ORDER BY rowid",
        f"DROP TABLE {z}",
        f"CREATE TABLE {z} (day TEXT CHECK (date(day, 'localtime') > '')) STRICT",
        f"INSERT INTO {z} VALUES (NULL)",
        f"INSERT INTO {z} VALUES ('2024-01-01')",
        f"DROP TABLE {z}",
    )

    # which of two broken constraints an INSERT and an UPDATE name, under each mode
    several(f"CREATE TABLE {z} (id INTEGER PRIMARY KEY, a INTEGER UNIQUE CHECK (a > 0), b TEXT NOT NULL DEFAULT 'd' CHECK (b <> 'x'), CONSTRAINT both CHECK (a < 50 OR b = 'big')) STRICT",
            f"INSERT INTO {z} VALUES (1, 1, 'a'), (2, 2, 'b'), (3, 3, 'c')")
    for act in ACTIONS:
        for v in ["1, -1, NULL", "1, -1, 'a'", "1, 60, 'x'", "9, 1, 'x'", "1, 2, 'x'", "1, 1, NULL", "9, -1, 'x'"]:
            s.add("BEGIN")
            hard["two constraints broken at once"] += s.would(f"INSERT INTO {z} VALUES ({v})") is not None
            s.change("INSERT", act, f"INTO {z} VALUES (20, 20, 'k'), ({v})")
            several(f"SELECT * FROM {z} ORDER BY id", "ROLLBACK")
        for v in ["1, 'q', 'x'", "1, 'q', NULL", "9, 'q', 'x'"]:
            s.add("BEGIN")
            hard["a type and a CHECK broken at once"] += s.would(f"INSERT INTO {z} VALUES ({v})") is not None
            # in a transaction, SQLite keeps the rows before a value of the wrong type under
            # these three, and undoes them outside of one; sql always undoes them
            before = "" if act in ("OR FAIL ", "OR IGNORE ", "OR ROLLBACK ") else "(20, 20, 'k'), "
            s.change("INSERT", act, f"INTO {z} VALUES {before}({v})")
            several(f"SELECT * FROM {z} ORDER BY id", "ROLLBACK")
        for v in ["a = 1, b = 'x'", "a = -1, b = NULL", "a = 60", "id = 1, a = -1", "id = 1, a = 1", "a = 'q', b = 'x'", "id = 1, b = 'x'"]:
            s.add("BEGIN")
            s.change("UPDATE", act, f"{z} SET {v} WHERE id = 2")
            several(f"SELECT * FROM {z} ORDER BY id", "ROLLBACK")
        # upserts that fail before and after the conflict, with a row before them
        for row, do in [("1, 'x'", "b = 'y'"), ("1, 'c'", "b = 'x'"), ("1, 'c'", "a = 2"), ("1, 'c'", "b = NULL"), ("1, 'c'", "a = 60"), ("1, 'c'", "a = 60, b = 'big'")]:
            s.add("BEGIN")
            s.add(f"INSERT INTO {z} VALUES (50, 5, 't')")
            s.upsert(act, f"INTO {z} (a, b) VALUES (10, 'c'), ({row}) ON CONFLICT (a) ", f"DO UPDATE SET {do}")
            several(f"SELECT * FROM {z} ORDER BY id", "ROLLBACK")
    several(f"DROP TABLE {z}")


def unread(s):
    """An UPDATE tests only the checks that read a column it sets: constant ones never."""
    z = s.z
    s.add(f"CREATE TABLE {z} (a INTEGER, b INTEGER, c INTEGER) STRICT")
    s.add(f"ALTER TABLE {z} ADD COLUMN d INTEGER CHECK (a < b OR 0) CHECK (d > 0)")
    for sql in [f"INSERT INTO {z} (a, b) VALUES (1, 2), (3, 4)", f"UPDATE {z} SET c = 5", f"UPDATE {z} SET a = 9", f"UPDATE {z} SET c = 1, b = 0",
                f"UPDATE {z} SET rowid = rowid + 10", f"UPDATE {z} SET d = 0", f"UPDATE {z} SET a = a", f"SELECT rowid, * FROM {z} ORDER BY rowid"]:
        s.add(sql, None, True)
    s.add(f"DROP TABLE {z}")


FORMS = [(f_insert, 14), (f_insert_u, 6), (f_insert_select, 5), (f_update, 14), (f_update_u, 5), (f_update_from, 3), (f_upsert, 14), (f_transaction, 5), (f_delete, 6)]


def check_state(s):
    s.add(f"SELECT * FROM {s.t} ORDER BY id", ordered=True)
    s.add(f"SELECT rowid, * FROM {s.u} ORDER BY rowid", ordered=True)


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
            unread(s)
        else:
            for n in range(PER):
                rng.choices(FORMS, weights)[0][0](s)
                if n % 12 == 11:
                    check_state(s)
            alter(s)
            alter(s)
        check_state(s)
        total += len(s.results)
        tables = [s.t, s.u, s.w, s.z]
        corpus.append({"schema": i, "tables": tables, "results": s.results})
        write_luau(OUT, i, "check_gen.py", tables, s.stmts)
    errors = write_json(OUT, corpus)
    none = [k for k, n in hard.items() if n == 0]
    if none:
        sys.exit("no statement came up for: " + ", ".join(none))
    print(f"{SCHEMAS + 1} schemas, {total} statements ({errors} errors in SQLite), SQLite {sqlite3.sqlite_version}")


main()
