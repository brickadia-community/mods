"""SQLite oracle for sql's foreign keys: to a row id, a UNIQUE column, a TEXT primary key, and
two columns, in one direction, in a circle, and to the table itself, with NO ACTION and
RESTRICT; broken and kept by INSERT, INSERT ... SELECT, upserts, UPDATE, UPDATE ... FROM, and
DELETE under each OR mode, in and out of transactions, together with NOT NULL, UNIQUE, CHECK,
and row id conflicts; indexes on their columns; and DROP TABLE and ALTER TABLE on both sides.
Writes the same corpus format as gen.py.

usage: python -I fk_gen.py <out dir> [schemas] [forms per schema] [seed]

Each statement runs on SQLite as it is made, with foreign keys turned on. The hard cases are
counted from SQLite's answers, and the generator fails when one of them never came up. The
actions, such as CASCADE, are in fk_act_gen.py. Left out, as they differ on purpose: keys between
columns of two types; a CREATE TABLE whose key the parent, already there, doesn't have; and, while
the parent of a key is missing or has no such key, the statements that SQLite fails and that don't
need it (a NULL key, a DELETE from the child, and an INSERT into the parent). Left out too is an
UPDATE OR REPLACE that SQLite fails with a UNIQUE error, which that mode never gives: it does on
a parent with two UNIQUE constraints and an ON UPDATE RESTRICT key, whatever its rows.
"""
import os
import random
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
KINDS = {"CHECK": "CHECK constraint failed", "NOT NULL": "NOT NULL constraint failed", "UNIQUE": "UNIQUE constraint failed",
         "FOREIGN KEY": "FOREIGN KEY constraint failed"}
BROKEN = KINDS["FOREIGN KEY"]
# how often each hard case came up
hard = {}
for act in ACTIONS:
    for kind in KINDS:
        hard[f"INSERT {act}{kind}"] = 0
        hard[f"UPDATE {act}{kind}"] = 0
    hard[f"upsert {act}key of the new row"] = 0
    hard[f"upsert {act}key of the changed row"] = 0
    hard[f"upsert {act}changed parent"] = 0
for name in [
    "DELETE refused", "DELETE of a parent's free row", "DELETE under RESTRICT", "OR REPLACE of a parent row refused",
    "OR REPLACE brings the key back", "RESTRICT refuses a key that comes back", "OR FAIL keeps rows", "OR FAIL undoes rows with a bad key",
    "a foreign key and another constraint broken at once", "a failure in a transaction", "OR ROLLBACK stays in the transaction",
    "a NULL key", "a NULL in a key of two columns", "self reference with RETURNING", "rows that point at each other", "INSERT ... SELECT refused",
    "UPDATE ... FROM refused", "DROP TABLE refused", "DROP TABLE of a parent", "DROP TABLE that points at itself", "DROP TABLE refused by RESTRICT",
    "RENAME TO of a parent", "RENAME COLUMN of a parent", "RENAME COLUMN of a child", "ADD COLUMN with a key", "ADD COLUMN refused",
    "DROP COLUMN with its key", "DROP COLUMN refused", "a parent without the key", "CREATE TABLE refused", "a parent made later",
]:
    hard[name] = 0

CODES = ["a", "b", "c", "d", "e", "k1", "k2", ""]


class Schema:
    """p (id, code, x, y, v), the parent; c (id, pid, code, x, y, g, n, v), whose keys point at
    p and g; g (name, c), which points back at c; s (id, up, k, uk, v), which points at itself;
    w and q, which ALTER changes; and the free names z and zp."""

    def __init__(self, i):
        self.i = i
        self.p, self.c, self.g, self.s = f"p{i}", f"c{i}", f"g{i}", f"s{i}"
        self.w, self.q, self.z, self.zp = f"w{i}", f"q{i}", f"z{i}", f"zp{i}"
        self.con = sqlite3.connect(":memory:", isolation_level=None)
        self.con.execute("PRAGMA foreign_keys = ON")
        self.stmts = []
        self.results = []

    def add(self, sql, params=None, ordered=False):
        had = self.con.in_transaction
        r = result(self.con, sql, params, ordered, not sql.startswith(("ALTER", "CREATE", "DROP")))
        if r["ok"]:
            r["changes"] = self.con.execute("SELECT changes()").fetchone()[0] if sql.startswith(("INSERT", "UPDATE", "DELETE")) else 0
        elif r["error"] == BROKEN and had:
            assert self.con.in_transaction
            hard["a failure in a transaction"] += 1
            if " OR ROLLBACK " in sql:
                hard["OR ROLLBACK stays in the transaction"] += 1
        self.stmts.append((sql, params, ordered))
        self.results.append(r)
        return r

    def would(self, sql, checked=True):
        """The error a statement would have now, or None, tried on a copy: with checked False,
        one without foreign keys."""
        copy = sqlite3.connect(":memory:", isolation_level=None)
        copy.deserialize(self.con.serialize())
        copy.execute(f"PRAGMA foreign_keys = {'ON' if checked else 'OFF'}")
        try:
            copy.execute(sql).fetchall()
        except sqlite3.Error as e:
            return str(e)
        finally:
            copy.close()
        return None

    def rows(self, name):
        return self.con.execute(f"SELECT count(*) FROM {name}").fetchone()[0]

    def change(self, verb, act, rest, ordered=False):
        """An INSERT or UPDATE under an OR mode, with its hard cases counted: under OR IGNORE
        and OR REPLACE, by the error the statement would have without the mode."""
        plain = f"{verb} {rest}"
        if act == "OR REPLACE " and (self.would(f"{verb} {act}{rest}") or "").startswith(KINDS["UNIQUE"]):
            return self.add("SELECT 1")
        why = self.would(plain) if act in ("OR IGNORE ", "OR REPLACE ") else None
        r = self.add(f"{verb} {act}{rest}", None, ordered)
        for text in {why, r.get("error")}:
            for kind, start in KINDS.items():
                if text and text.startswith(start):
                    hard[f"{verb} {act}{kind}"] += 1
        return r

    def upsert(self, act, head, do, parent=False):
        new = self.would(f"INSERT {head}DO NOTHING")
        r = self.add(f"INSERT {act}{head}{do}")
        if new == BROKEN:
            hard[f"upsert {act}key of the new row"] += 1
        elif not r["ok"] and r["error"] == BROKEN:
            hard[f"upsert {act}{'changed parent' if parent else 'key of the changed row'}"] += 1

    def keys(self, sql):
        return [r[0] if len(r) == 1 else r for r in self.con.execute(sql).fetchall()]

    def setup(self):
        p, c, g, s, i = self.p, self.c, self.g, self.s, self.i
        def act():
            return rng.choice(["", "", " ON DELETE RESTRICT", " ON UPDATE RESTRICT", " ON DELETE RESTRICT ON UPDATE RESTRICT", " ON UPDATE NO ACTION MATCH SIMPLE",
                               " DEFERRABLE", " NOT DEFERRABLE INITIALLY IMMEDIATE"])
        pair, to = rng.choice([("x, y", "x, y"), ("y, x", "y, x")])
        parent = (f"CREATE TABLE {p} (id INTEGER PRIMARY KEY{' AUTOINCREMENT' if i % 3 == 1 else ''}, code TEXT{' UNIQUE' if i % 2 else ''}, "
                  f"x INTEGER, y TEXT, v INTEGER NOT NULL DEFAULT 1 CHECK (v <> 7){', UNIQUE (y, x)' if i % 4 < 2 else ''}) STRICT")
        child = (f"CREATE TABLE {c} (id INTEGER PRIMARY KEY, pid INTEGER REFERENCES {rng.choice([p, p + '(id)', p.upper()])}{act()}, "
                 f"code TEXT CONSTRAINT to_code REFERENCES {p}(code){act()}, x INTEGER, y TEXT, g TEXT REFERENCES {g}{act()}, n INTEGER UNIQUE, "
                 f"v INTEGER NOT NULL DEFAULT 1 CHECK (v <> 7), FOREIGN KEY ({pair}) REFERENCES {p}({to}){act()}) STRICT")
        # the child first in half of the schemas, so that its parent is made later
        for sql in [child, parent] if i % 2 else [parent, child]:
            # a CREATE TABLE after the parent's indexes, which its keys need
            if sql is child and not i % 2:
                self.parent_indexes()
            assert self.add(sql)["ok"], self.results[-1]
        if i % 2:
            self.parent_indexes()
            hard["a parent made later"] += 1
        if i % 3 == 0:
            assert self.add(f"CREATE INDEX {c}_pid ON {c} (pid)")["ok"]
        assert self.add(f"CREATE TABLE {g} (name TEXT PRIMARY KEY, c INTEGER REFERENCES {c}{act()}) STRICT")["ok"]
        assert self.add(f"CREATE TABLE {s} (id INTEGER PRIMARY KEY, up INTEGER REFERENCES {s}{act()}, k TEXT UNIQUE, uk TEXT REFERENCES {s}(k){act()}, "
                        f"v INTEGER NOT NULL DEFAULT 1) STRICT")["ok"]
        self.add(f"INSERT INTO {p} (id, code, x, y) VALUES (1, 'a', 1, 'k'), (2, 'b', 1, 'm'), (3, 'c', 2, 'k'), (4, 'd', NULL, 'k'), (5, NULL, 3, 'k')")
        self.add(f"INSERT INTO {g} (name) VALUES ('g1'), ('g2'), ('g3')")
        self.add(f"INSERT INTO {c} (pid, code, x, y, g, n) VALUES (1, 'a', 1, 'k', 'g1', 1), (2, NULL, 1, NULL, NULL, 2), (NULL, 'b', NULL, 'q', 'g2', 3)")
        self.add(f"INSERT INTO {s} (id, up, k, uk) VALUES (1, 1, 'a', 'b'), (2, 1, 'b', 'a'), (3, 4, 'c', NULL), (4, 3, NULL, 'c')")

    def parent_indexes(self):
        i, p = self.i, self.p
        if not i % 2:
            assert self.add(f"CREATE UNIQUE INDEX {p}_code ON {p} (code)")["ok"]
        if i % 4 >= 2:
            assert self.add(f"CREATE UNIQUE INDEX {p}_pair ON {p} (x, y)")["ok"]

    def some(self, sql, others, right=0.75):
        """Mostly one of the keys sql gives, else one of others."""
        have = self.keys(sql)
        return rng.choice(have) if have and rng.random() < right else rng.choice(others)

    def prow(self):
        taken = f"SELECT id FROM {self.p}"
        return [self.some(taken, [None, 6, 7, 8, 9, 10], 0.3), self.some(f"SELECT code FROM {self.p}", CODES + [None], 0.2),
                rng.choice([1, 2, 3, 4, None]), rng.choice(["k", "m", "q", "r", None]), rng.choice([1, 1, 1, 2, 3, 4, 5, 7, None])]

    def crow(self):
        x, y = self.some(f"SELECT x, y FROM {self.p}", [(1, "zz"), (None, "k"), (9, None)], 0.8)
        if x is None or y is None:
            hard["a NULL in a key of two columns"] += 1
        return [None if rng.random() < 0.7 else rng.randint(1, 12), self.some(f"SELECT id FROM {self.p}", [None, None, 0, 77], 0.8),
                self.some(f"SELECT code FROM {self.p}", [None, None, "zz"], 0.8), x, y, self.some(f"SELECT name FROM {self.g}", [None, None, "zz"], 0.6),
                rng.choice([None, None, rng.randint(1, 40)]), rng.choice([1, 1, 1, 1, 2, 3, 4, 7, None])]

    def srow(self):
        i = rng.choice([None, rng.randint(1, 9), rng.randint(5, 14)])
        k = rng.choice(CODES + [None])
        return [i, self.some(f"SELECT id FROM {self.s}", [None, i, i, 50], 0.5), k, self.some(f"SELECT k FROM {self.s}", [None, k, k, "zz"], 0.5), rng.choice([1, 2, 3, 3, None] if rng.random() < 0.2 else [1, 2, 3])]


def values(rows):
    return ", ".join("(" + ", ".join(lit(v) for v in row) + ")" for row in rows)


def returning():
    return rng.choice(["", "", "", " RETURNING *", " RETURNING id"])


def cond():
    # on columns with no index, so that both engines change the rows in the same order
    return rng.choice([f"id > {rng.randint(0, 9)}", f"id = {rng.randint(1, 9)}", f"id = {rng.randint(1, 9)}", f"id IN ({rng.randint(1, 6)}, {rng.randint(1, 9)})",
                       "v > 1", "v = 3", "id % 2 = 0", "1"])


def note_insert(s, act, name, before, r, plain):
    if act == "OR FAIL " and not r["ok"]:
        if s.rows(name) > before:
            hard["OR FAIL keeps rows"] += 1
        elif r["error"] == BROKEN:
            hard["OR FAIL undoes rows with a bad key"] += 1
    if not r["ok"] and r["error"].startswith(tuple(KINDS.values())):
        other = s.would(plain, False)
        if other and r["error"] != other or r["error"] != BROKEN and other is None:
            hard["a foreign key and another constraint broken at once"] += 1


def f_insert_c(s):
    act = rng.choice(ACTIONS)
    rows = [s.crow() for _ in range(rng.choice([1, 1, 1, 2, 3]))]
    before = s.rows(s.c)
    if rng.random() < 0.15:
        r = s.change("INSERT", act, f"INTO {s.c} (pid, v) VALUES {values([[row[1], row[7]] for row in rows])}{returning()}")
    else:
        r = s.change("INSERT", act, f"INTO {s.c} VALUES {values(rows)}{returning()}")
        note_insert(s, act, s.c, before, r, f"INSERT INTO {s.c} VALUES {values(rows)}")
    if r["ok"] and any(row[1] is None for row in rows):
        hard["a NULL key"] += 1


def f_insert_p(s):
    act = rng.choice(ACTIONS)
    rows = [s.prow() for _ in range(rng.choice([1, 1, 2, 3]))]
    r = s.change("INSERT", act, f"INTO {s.p} VALUES {values(rows)}{returning()}")
    if act == "OR REPLACE ":
        if not r["ok"] and r["error"] == BROKEN:
            hard["OR REPLACE of a parent row refused"] += 1


def f_insert_s(s):
    act = rng.choice(ACTIONS)
    rows = [s.srow() for _ in range(rng.choice([1, 1, 2, 3]))]
    if rng.random() < 0.3:
        a, b = rng.sample(range(5, 15), 2)
        rows = [[a, b, None, None, 1], [b, a, None, None, 1]]
    ret = returning()
    r = s.change("INSERT", act, f"INTO {s.s} VALUES {values(rows)}{ret}")
    if r["ok"] and ret and any(row[0] is not None and row[0] == row[1] for row in rows):
        hard["self reference with RETURNING"] += 1
    if r["ok"] and len(rows) == 2 and rows[0][0] is not None and rows[0][0] == rows[1][1] and rows[0][1] == rows[1][0]:
        hard["rows that point at each other"] += 1


def f_insert_g(s):
    act = rng.choice(ACTIONS)
    rows = [[rng.choice(["g1", "g2", "g3", "g4", "g5", "g6", None]), s.some(f"SELECT id FROM {s.c}", [None, 99], 0.7)] for _ in range(rng.choice([1, 1, 2]))]
    s.change("INSERT", act, f"INTO {s.g} VALUES {values(rows)}{rng.choice(['', '', ' RETURNING *'])}")


def f_insert_select(s):
    act = rng.choice(ACTIONS)
    r = s.change("INSERT", act, rng.choice([
        f"INTO {s.c} (pid, code, v) SELECT id + {rng.choice([0, 0, 1])}, code, v FROM {s.p} WHERE {cond()} ORDER BY id{returning()}",
        f"INTO {s.c} (pid, x, y) SELECT id, x, y FROM {s.p} WHERE {cond()} ORDER BY id LIMIT 3",
        f"INTO {s.s} (up, v) SELECT id, 1 FROM {s.p} WHERE {cond()} ORDER BY id LIMIT 3",
        f"INTO {s.g} SELECT 'g' || id, id FROM {s.c} WHERE {cond()} ORDER BY id LIMIT 3",
    ]))
    if not r["ok"] and r["error"] == BROKEN:
        hard["INSERT ... SELECT refused"] += 1


def csets(s):
    return ", ".join(rng.sample([
        f"pid = {rng.choice([lit(s.some(f'SELECT id FROM {s.p}', [None, 77])), 'pid + 1', 'pid', 'id'])}",
        f"code = {rng.choice([lit(s.some(f'SELECT code FROM {s.p}', [None, 'zz'])), 'code', 'NULL'])}",
        rng.choice(["x = 1", "x = NULL", "y = 'k'", "x = 1, y = 'k'", "x = 2, y = 'k'", "x = 8", "x = x + 1"]),
        f"g = {lit(s.some(f'SELECT name FROM {s.g}', [None, 'zz']))}",
        rng.choice(["id = id + 20", "id = id", "id = 3", "rowid = 50"]),
        rng.choice(["n = 1", "n = NULL", "n = n + 1", "n = id"]),
        rng.choice(["v = 1", "v = 2", "v = v + 1", "v = 7", "v = NULL"]),
    ], rng.choice([1, 1, 1, 2, 3])))


def psets():
    return ", ".join(rng.sample([
        rng.choice(["id = id", "id = id + 10", "id = id + 1", "id = 1", "id = 6 - id", "rowid = 40"]),
        rng.choice(["code = code", "code = 'a'", "code = code || 'x'", "code = NULL", "code = 'n' || id"]),
        rng.choice(["x = x", "x = x + 1", "y = 'm'", "x = 1, y = 'k'", "y = y || 'q'", "x = NULL"]),
        rng.choice(["v = 1", "v = v + 1", "v = 3", "v = 7", "v = NULL"]),
    ], rng.choice([1, 1, 2])))


def f_update_c(s):
    s.change("UPDATE", rng.choice(ACTIONS), f"{s.c} SET {csets(s)} WHERE {cond()}{returning()}")


def f_update_p(s):
    s.change("UPDATE", rng.choice(ACTIONS), f"{s.p} SET {psets()} WHERE {cond()}{returning()}")


def f_update_s(s):
    s.change("UPDATE", rng.choice(ACTIONS), f"{s.s} SET " + rng.choice([
        "up = id", "up = NULL", "up = up + 1", "id = id + 1", "id = id + 1, up = up + 1", "id = 20, up = 20", "k = k || 'x'", "k = k || 'x', uk = uk || 'x'", "uk = k", "uk = 'zz'",
        "k = 'a'", "v = NULL", "k = NULL", "id = id", "up = 2",
    ]) + f" WHERE {cond()}{returning()}")


def f_update_g(s):
    s.change("UPDATE", rng.choice(ACTIONS), f"{s.g} SET " + rng.choice(["c = NULL", "c = 1", "c = 99", "name = name || 'x'", "name = 'g1'", "name = name"]) + rng.choice(["", " WHERE rowid = 1", " WHERE rowid > 1"]))


def f_update_from(s):
    r = s.change("UPDATE", rng.choice(ACTIONS), rng.choice([
        f"{s.c} SET pid = x.n FROM (SELECT max(id) + {rng.choice([0, 1])} AS n FROM {s.p}) AS x WHERE {s.c}.id = {rng.randint(1, 6)}",
        f"{s.p} SET id = x.n FROM (SELECT max(id) + 1 AS n FROM {s.p}) AS x WHERE {s.p}.id = {rng.randint(1, 6)}",
    ]))
    if not r["ok"] and r["error"] == BROKEN:
        hard["UPDATE ... FROM refused"] += 1


def f_upsert(s):
    act = rng.choice(ACTIONS)
    kind = rng.randint(0, 2)
    if kind == 0:
        # on the child: the new row, or the one it meets, can have a bad key
        n = s.some(f"SELECT n FROM {s.c} WHERE n IS NOT NULL", [31, 32, 33], 0.7)
        key = s.some(f"SELECT id FROM {s.p}", [None, 77, 78], 0.7)
        do = rng.choice(["DO UPDATE SET pid = excluded.pid", "DO UPDATE SET pid = 77", "DO UPDATE SET v = v + 1", "DO UPDATE SET pid = 1, code = 'a'", "DO UPDATE SET id = id + 30", "DO NOTHING", "DO UPDATE SET pid = 77 WHERE v > 1"])
        s.upsert(act, f"INTO {s.c} (pid, n) VALUES ({lit(key)}, {n}) ON CONFLICT (n) ", do + returning())
    elif kind == 1:
        i = s.some(f"SELECT id FROM {s.p}", [21, 22], 0.8)
        do = rng.choice(["DO UPDATE SET id = id + 30", "DO UPDATE SET code = excluded.code", "DO UPDATE SET code = code || 'y'", "DO UPDATE SET v = 2", "DO UPDATE SET x = 5, y = 'k'", "DO NOTHING"])
        s.upsert(act, f"INTO {s.p} (id, x) VALUES ({i}, {rng.randint(1, 5)}) ON CONFLICT (id) ", do + returning(), True)
    else:
        k = s.some(f"SELECT k FROM {s.s} WHERE k IS NOT NULL", ["n1", "n2"], 0.7)
        do = rng.choice(["DO UPDATE SET up = id", "DO UPDATE SET uk = 'zz'", "DO UPDATE SET k = k || 'y'", "DO UPDATE SET up = excluded.up", "DO NOTHING"])
        s.upsert(act, f"INTO {s.s} (up, k) VALUES ({lit(s.some(f'SELECT id FROM {s.s}', [None, 50], 0.7))}, {lit(k)}), (NULL, 'n3') ON CONFLICT (k) ", do + returning())


def f_delete(s):
    name = rng.choice([s.p, s.p, s.p, s.c, s.s, s.s, s.g])
    where = cond() if name != s.g else rng.choice(["rowid = 1", "rowid > 2", "1"])
    had = s.rows(name)
    r = s.add(f"DELETE FROM {name} WHERE {where}{rng.choice(['', '', ' RETURNING *'])}")
    if not r["ok"]:
        hard["DELETE refused"] += 1
    elif name == s.p and s.rows(name) < had:
        hard["DELETE of a parent's free row"] += 1


def f_fill(s):
    """Puts rows back that the deletes took, and takes some away when there are many."""
    if s.rows(s.p) < 4:
        s.add(f"INSERT OR IGNORE INTO {s.p} (id, code, x, y) VALUES (1, 'a', 1, 'k'), (2, 'b', 1, 'm'), (3, 'c', 2, 'k'), (6, 'e', 4, 'q')")
    if s.rows(s.g) < 2:
        s.add(f"INSERT OR IGNORE INTO {s.g} (name) VALUES ('g1'), ('g2')")
    if s.rows(s.s) < 3:
        s.add(f"INSERT OR IGNORE INTO {s.s} (id, up, k) VALUES (1, 1, 'a'), (2, 1, 'b'), (3, 2, NULL)")
    if s.rows(s.c) > 14:
        s.add(f"UPDATE {s.g} SET c = NULL")
        s.add(f"DELETE FROM {s.c} WHERE id % 3 > 0")
    if s.rows(s.s) > 14:
        s.add(f"UPDATE {s.s} SET up = NULL, uk = NULL")
        s.add(f"DELETE FROM {s.s} WHERE id % 3 > 0")


def f_index(s):
    """An index on a key's own columns, or on two of them in another order."""
    n = rng.choice(["i1", "i2"])
    s.add(rng.choice([f"CREATE INDEX IF NOT EXISTS {s.c}_{n} ON {s.c} ({rng.choice(['pid', 'code', 'y, x', 'x', 'g'])})", f"DROP INDEX IF EXISTS {s.c}_{n}", f"DROP INDEX IF EXISTS {s.c}_pid"]))


def f_select(s):
    s.add(rng.choice([
        f"SELECT * FROM {s.c} WHERE pid = {rng.randint(1, 4)}", f"SELECT id FROM {s.c} WHERE code = 'a' AND v > 0", f"SELECT id FROM {s.c} WHERE x = 1 AND y = 'k'",
        f"SELECT {s.p}.id, {s.c}.id FROM {s.p} JOIN {s.c} ON {s.c}.pid = {s.p}.id", f"SELECT a.id, b.id FROM {s.s} AS a LEFT JOIN {s.s} AS b ON b.up = a.id",
        f"SELECT id FROM {s.p} WHERE NOT EXISTS (SELECT 1 FROM {s.c} WHERE pid = {s.p}.id)",
    ]))


CHANGES = [(f_insert_c, 14), (f_insert_p, 9), (f_insert_s, 8), (f_insert_g, 4), (f_insert_select, 4), (f_update_c, 10), (f_update_p, 12), (f_update_s, 8), (f_update_g, 3),
           (f_update_from, 3), (f_upsert, 12), (f_delete, 9)]


def f_transaction(s):
    s.add("BEGIN")
    for _ in range(rng.randint(2, 5)):
        rng.choices([f for f, _ in CHANGES], [n for _, n in CHANGES])[0](s)
        if rng.random() < 0.3:
            s.add("SAVEPOINT p")
            rng.choice([f_update_p, f_delete, f_insert_c])(s)
            s.add(rng.choice(["ROLLBACK TO p", "RELEASE p"]))
    # a UNIQUE, NOT NULL, or CHECK that fails under OR ROLLBACK ends the transaction
    s.add(rng.choice(["COMMIT", "COMMIT", "ROLLBACK"]))


FORMS = CHANGES + [(f_transaction, 8), (f_fill, 14), (f_index, 4), (f_select, 6)]


# --- ALTER TABLE -----------------------------------------------------------------------------

NAMES = ["k", "m_1", "Zed", "n2", "long_name", "x9", '"odd name"', '"a-b"', '[in brackets]', '"say ""hi"""', '`tick`', '"order"', '"a,b"', '"100%"']


def ident(n):
    return '"' + n.replace('"', '""') + '"'


def alter(s):
    """Makes a parent q and a child w, changes both, and tries rows on them after each change."""
    names = {"q": s.q, "w": s.w}
    assert s.add(f"CREATE TABLE {s.q} (id INTEGER PRIMARY KEY, a TEXT UNIQUE, b INTEGER, c TEXT, up INTEGER REFERENCES {s.q}, UNIQUE (b, c)) STRICT")["ok"]
    assert s.add(f"CREATE TABLE {s.w} (r INTEGER REFERENCES {s.q}, a TEXT REFERENCES {s.q}(a) ON DELETE RESTRICT, b INTEGER, c TEXT, free INTEGER, "
                 f"FOREIGN KEY (b, c) REFERENCES {s.q}(b, c)) STRICT")["ok"]
    s.add(f"INSERT INTO {s.q} VALUES (1, 'a', 1, 'k', 1), (2, 'b', 1, 'm', NULL), (3, 'c', 2, 'k', 2)")

    def info(which):
        return s.con.execute(f"PRAGMA table_info({ident(names[which])})").fetchall()

    def rows():
        w, q = ident(names["w"]), ident(names["q"])
        cols = info("w")
        for _ in range(3):
            row = [rng.choice([1, 2, 3, 3, 9, None]) if ty != "TEXT" else rng.choice(["a", "b", "k", "m", None]) for _, _, ty, *_ in cols]
            s.change("INSERT", "", f"INTO {w} ({', '.join(ident(c[1]) for c in cols)}) VALUES {values([row])}")
        c = rng.choice(info("q"))
        s.change("UPDATE", "", f"{q} SET {ident(c[1])} = {rng.choice(['9', 'NULL', ident(c[1])])} WHERE rowid = {rng.randint(1, 3)}")
        s.add(f"DELETE FROM {q} WHERE rowid = {rng.randint(1, 3)}")
        s.add(f"INSERT OR IGNORE INTO {q} VALUES (1, 'a', 1, 'k', 1), (2, 'b', 1, 'm', NULL), (3, 'c', 2, 'k', 2)")
        s.add(f"SELECT rowid, * FROM {w} ORDER BY rowid", ordered=True)
        s.add(f"SELECT * FROM {q} ORDER BY rowid", ordered=True)

    rows()
    free = NAMES[:]
    rng.shuffle(free)
    for step in range(10):
        kind = rng.choice(["col", "col", "col", "table", "add", "add", "drop"])
        which = rng.choice("qw")
        name = ident(names[which])
        if kind == "col":
            old = rng.choice(info(which))[1]
            new = free.pop() if free else "zz"
            ok = s.add(f"ALTER TABLE {name} RENAME COLUMN {ident(old)} TO {new}")["ok"]
            hard[f"RENAME COLUMN of a {'parent' if which == 'q' else 'child'}"] += ok
        elif kind == "table":
            new = f"{which}{s.i} {step}" if step % 2 else f"{which}{s.i}_{step}"
            if s.add(f"ALTER TABLE {name} RENAME TO {ident(new)}")["ok"]:
                names[which] = new
                hard["RENAME TO of a parent"] += which == "q"
        elif kind == "add" and which == "w":
            default = rng.choice(["", "", " DEFAULT NULL", " DEFAULT 1"])
            r = s.add(f"ALTER TABLE {name} ADD COLUMN n_{step} INTEGER{default} REFERENCES {ident(names[rng.choice('qq')])}{rng.choice(['', ' ON DELETE RESTRICT'])}")
            hard["ADD COLUMN with a key" if r["ok"] else "ADD COLUMN refused"] += 1
        elif kind == "drop" and which == "w":
            cols = info("w")
            if len(cols) > 3:
                old = rng.choice(cols)[1]
                had = len(s.con.execute(f"PRAGMA foreign_key_list({name})").fetchall())
                r = s.add(f"ALTER TABLE {name} DROP COLUMN {ident(old)}")
                if not r["ok"]:
                    hard["DROP COLUMN refused"] += 1
                elif len(s.con.execute(f"PRAGMA foreign_key_list({name})").fetchall()) < had:
                    hard["DROP COLUMN with its key"] += 1
        rows()
    r = s.add(f"DROP TABLE {ident(names['q'])}")
    hard["DROP TABLE refused"] += not r["ok"]
    s.add(f"DROP TABLE {ident(names['w'])}")
    s.add(f"DROP TABLE IF EXISTS {ident(names['q'])}")


# --- hand-picked -----------------------------------------------------------------------------

def fixed(s):
    z, zp = s.z, s.zp

    def several(*sqls):
        for sql in sqls:
            s.add(sql, None, sql.startswith("SELECT"))

    def state():
        several(f"SELECT * FROM {zp} ORDER BY id", f"SELECT * FROM {z} ORDER BY id")

    # how a key is written
    several(f"CREATE TABLE {zp} (id INTEGER PRIMARY KEY, a INTEGER UNIQUE, b TEXT, UNIQUE (a, b)) STRICT", f"INSERT INTO {zp} VALUES (1, 1, 'a'), (2, 2, 'b')")
    for body in [
        f"a INTEGER REFERENCES", f"a INTEGER REFERENCES {zp}()", f"a INTEGER REFERENCES {zp}(id, a)", f"a INTEGER, FOREIGN KEY (a) REFERENCES {zp}(id, a)",
        f"a INTEGER, FOREIGN KEY (zz) REFERENCES {zp}(id)", f"a INTEGER, FOREIGN KEY (rowid) REFERENCES {zp}(id)", f"a INTEGER, FOREIGN KEY REFERENCES {zp}(id)",
        f"a INTEGER, FOREIGN KEY () REFERENCES {zp}(id)", f"a INTEGER, FOREIGN KEY (a)", f"a INTEGER, FOREIGN (a) REFERENCES {zp}(id)", f"a INTEGER REFERENCES {zp}(id ASC)",
        f"a INTEGER REFERENCES {zp} ON DELETE", f"a INTEGER REFERENCES {zp} ON DELETE NO", f"a INTEGER REFERENCES {zp} ON DELETE SET",
        f"a INTEGER REFERENCES {zp} DEFERRABLE INITIALLY", f"a INTEGER REFERENCES {zp} INITIALLY DEFERRED", f"a INTEGER REFERENCES {zp} DEFERRABLE ON DELETE RESTRICT",
        f"a INTEGER, REFERENCES {zp}", f"a INTEGER, FOREIGN KEY (a, a, zz) REFERENCES {zp}",
    ]:
        r = s.add(f"CREATE TABLE {z} ({body}) STRICT")
        assert not r["ok"], body
        hard["CREATE TABLE refused"] += 1
    for body in [
        f"id INTEGER PRIMARY KEY, a INTEGER REFERENCES {zp}", f"id INTEGER PRIMARY KEY, a INTEGER REFERENCES `{zp}`([id])", f"id INTEGER PRIMARY KEY, a INTEGER REFERENCES [{zp}](\"ID\") NOT DEFERRABLE",
        f"id INTEGER PRIMARY KEY, a INTEGER CONSTRAINT x REFERENCES {zp} ON DELETE NO ACTION ON DELETE RESTRICT ON UPDATE RESTRICT ON UPDATE NO ACTION DEFERRABLE INITIALLY IMMEDIATE UNIQUE",
        f"id INTEGER PRIMARY KEY, a INTEGER, FOREIGN KEY (a) REFERENCES {zp} FOREIGN KEY (a) REFERENCES {zp}(a)", f"id INTEGER PRIMARY KEY, a INTEGER REFERENCES {zp} REFERENCES {zp}(a) DEFERRABLE",
        f"id INTEGER PRIMARY KEY REFERENCES {zp}, a INTEGER DEFERRABLE", f"id INTEGER PRIMARY KEY, a INTEGER NOT NULL REFERENCES {zp} NOT DEFERRABLE INITIALLY DEFERRED CHECK (a > 0)",
        f"id INTEGER PRIMARY KEY, a INTEGER, b TEXT, CONSTRAINT pair FOREIGN KEY (b, a) REFERENCES {zp}(b, a) MATCH SIMPLE", f"id INTEGER PRIMARY KEY, a INTEGER, FOREIGN KEY (id) REFERENCES {zp}(id), FOREIGN KEY (a) REFERENCES {zp}(a)",
    ]:
        assert s.add(f"CREATE TABLE {z} ({body}) STRICT")["ok"], body
        several(*[f"INSERT INTO {z} (id, a) VALUES ({v})" for v in ["1, 1", "2, 5", "5, 2", "NULL, NULL", "2, 2"]], f"UPDATE {zp} SET a = 3 WHERE id = 1", f"UPDATE {zp} SET id = 3 WHERE id = 1",
                f"DELETE FROM {zp} WHERE id = 1", f"SELECT * FROM {z} ORDER BY id", f"DROP TABLE {z}", f"INSERT OR REPLACE INTO {zp} VALUES (1, 1, 'a')", f"DELETE FROM {zp} WHERE id = 3")
    several(f"DROP TABLE {zp}")

    # each kind of broken constraint under each mode, alone and two at once, on the child
    several(f"CREATE TABLE {zp} (id INTEGER PRIMARY KEY, k TEXT UNIQUE, v INTEGER) STRICT", f"INSERT INTO {zp} VALUES (1, 'a', 1), (2, 'b', 2), (3, 'c', 3), (4, 'd', 4)",
            f"CREATE TABLE {z} (id INTEGER PRIMARY KEY, a INTEGER REFERENCES {zp}, k TEXT REFERENCES {zp}(k) ON DELETE RESTRICT ON UPDATE RESTRICT, n INTEGER UNIQUE, v INTEGER NOT NULL DEFAULT 1 CHECK (v < 9)) STRICT",
            f"INSERT INTO {z} VALUES (1, 1, 'a', 1, 1), (2, 1, NULL, 2, 1), (3, NULL, 'b', 3, 1)")
    for act in ACTIONS:
        for v in ["9, 9, NULL, 9, 1", "9, 1, 'zz', 9, 1", "1, 9, NULL, 9, 1", "9, 9, NULL, 1, 1", "9, 9, NULL, 9, 9", "9, 9, NULL, 9, NULL", "9, 1, 'a', 1, 1", "9, 1, 'a', 9, 9", "9, 1, 'a', 9, NULL"]:
            for before in ["", "(20, 3, 'c', 20, 1), ", "(20, 30, 'c', 20, 1), "]:
                s.add("BEGIN")
                had = s.rows(z)
                r = s.change("INSERT", act, f"INTO {z} VALUES {before}({v})")
                note_insert(s, act, z, had, r, f"INSERT INTO {z} VALUES {before}({v})")
                state()
                s.add("ROLLBACK")
            s.change("INSERT", act, f"INTO {z} VALUES ({v})")
            s.add(f"DELETE FROM {z} WHERE id = 9")
            s.add(f"INSERT OR REPLACE INTO {z} VALUES (1, 1, 'a', 1, 1)")
        for v in ["a = 9", "k = 'zz'", "a = 9, n = 2", "a = 9, v = 9", "a = 9, v = NULL", "id = 2, a = 9", "a = 2, k = 'c'", "a = NULL, k = NULL", "n = 2", "id = 2", "v = 9", "v = NULL"]:
            for where in ["id = 1", "id < 3", "1"]:
                s.add("BEGIN")
                s.change("UPDATE", act, f"{z} SET {v} WHERE {where}")
                state()
                s.add("ROLLBACK")
        # the parent: a row replaced whose key comes back, or doesn't
        for v in ["1, 'a', 5", "1, 'x', 5", "9, 'a', 5", "4, 'd', 5", "9, 'b', 5", "3, 'c', 1), (1, 'a', 6"]:
            s.add("BEGIN")
            plain = s.would(f"INSERT INTO {zp} VALUES ({v})") is not None
            r = s.change("INSERT", act, f"INTO {zp} VALUES ({v})")
            if act == "OR REPLACE " and plain:
                hard["OR REPLACE brings the key back" if r["ok"] else "RESTRICT refuses a key that comes back" if "'a'" in v else "OR REPLACE of a parent row refused"] += 1
            state()
            s.add("ROLLBACK")
        for v in ["id = 9 WHERE id = 1", "id = 9 WHERE id = 4", "id = id + 1", "id = 5 - id", "id = id", "k = 'x' WHERE id = 1", "k = k", "k = 'x' WHERE id = 3", "id = 2 WHERE id = 1", "k = 'b' WHERE id = 4", "v = v + 1"]:
            s.add("BEGIN")
            s.change("UPDATE", act, f"{zp} SET {v}")
            state()
            s.add("ROLLBACK")
        for row, do in [("9, 1", "a = 2"), ("1, 1", "a = 9"), ("1, 1", "a = 2"), ("9, 1", "v = 3"), ("9, 50", "a = 1"), ("1, 1", "v = 9"), ("1, 1", "id = 30"), ("9, 1", "id = 30"), ("9, 1", "a = 9")]:
            for before in ["", "(3, 40), "]:
                s.add("BEGIN")
                s.upsert(act, f"INTO {z} (a, n) VALUES {before}({row}) ON CONFLICT (n) ", f"DO UPDATE SET {do}")
                state()
                s.add("ROLLBACK")
        for i, do in [(1, "id = 9"), (1, "k = 'x'"), (4, "id = 9"), (4, "k = 'x'"), (1, "v = 9"), (3, "k = 'a'")]:
            s.add("BEGIN")
            s.upsert(act, f"INTO {zp} (id, v) VALUES ({i}, 0) ON CONFLICT (id) ", f"DO UPDATE SET {do}", True)
            state()
            s.add("ROLLBACK")
    for where in ["id = 1", "id = 2", "id = 4", "id > 2", "1"]:
        s.add("BEGIN")
        r = s.add(f"DELETE FROM {zp} WHERE {where}")
        hard["DELETE refused"] += not r["ok"]
        hard["DELETE under RESTRICT"] += where == "id = 2" and not r["ok"]
        state()
        s.add("ROLLBACK")

    # the row id after a statement that a key fails, in and out of a transaction
    for begin, end in [("SELECT 1", "SELECT 1"), ("BEGIN", "ROLLBACK")]:
        several(begin, f"INSERT INTO {z} (id, a) VALUES (100, 1)")
        for sql in [
            f"INSERT INTO {z} (id, a) VALUES (101, 9)", f"INSERT INTO {z} (id, a) VALUES (102, 9) RETURNING id", f"INSERT INTO {z} (id, a) VALUES (103, 1), (104, 9)", f"INSERT INTO {z} (id, a) SELECT 105, 9",
            f"INSERT OR REPLACE INTO {z} (id, a) VALUES (106, 9)", f"INSERT OR REPLACE INTO {z} (a) VALUES (9)", f"INSERT OR IGNORE INTO {z} (id, a) VALUES (107, 9)", f"INSERT OR FAIL INTO {z} (id, a) VALUES (108, 9)",
            f"INSERT INTO {z} (id, a) VALUES (109, 9) ON CONFLICT DO NOTHING", f"INSERT INTO {z} (id, a) VALUES (110, 9) ON CONFLICT (id) DO UPDATE SET a = 1", f"INSERT INTO {z} (id, a) VALUES (111, 9) ON CONFLICT (id) DO UPDATE SET v = 1",
            f"INSERT INTO {z} (id, a) VALUES (112, 9) ON CONFLICT (id) DO UPDATE SET id = 7", f"INSERT INTO {z} (id, a, n) VALUES (113, 1, 1)", f"UPDATE {z} SET a = 9", f"DELETE FROM {zp}",
        ]:
            s.add(sql)
            s.add(f"SELECT count(*) FROM {z}")
        several(f"DELETE FROM {z} WHERE id = 100", end)

    # indexes: one on the key's columns, and the parent's own, which goes and comes back
    several(f"CREATE INDEX {z}_a ON {z} (a)", f"INSERT INTO {z} (id, a) VALUES (50, 9)", f"DELETE FROM {zp} WHERE id = 1", f"DROP INDEX {z}_a", f"DELETE FROM {zp} WHERE id = 1", f"INSERT INTO {z} (id, a) VALUES (50, 9)",
            f"DROP TABLE {z}", f"DROP TABLE {zp}", f"CREATE TABLE {zp} (id INTEGER PRIMARY KEY, a INTEGER, b TEXT) STRICT", f"CREATE UNIQUE INDEX {zp}_a ON {zp} (b, a)", f"INSERT INTO {zp} VALUES (1, 1, 'a'), (2, 2, 'b')",
            f"CREATE TABLE {z} (id INTEGER PRIMARY KEY, x INTEGER, y TEXT, FOREIGN KEY (x, y) REFERENCES {zp}(a, b)) STRICT", f"INSERT INTO {z} VALUES (1, 1, 'a')", f"INSERT INTO {z} VALUES (2, 1, 'b')", f"DROP INDEX {zp}_a")
    for sql in [f"INSERT INTO {z} VALUES (3, 1, 'a')", f"UPDATE {z} SET x = 2", f"DELETE FROM {zp} WHERE id = 1", f"UPDATE {zp} SET a = 5"]:
        r = s.add(sql)
        hard["a parent without the key"] += not r["ok"] and r["error"].startswith("foreign key mismatch")
    several(f"UPDATE {z} SET id = 8 WHERE id = 1", f"CREATE UNIQUE INDEX {zp}_b ON {zp} (a, b)", f"INSERT INTO {z} VALUES (3, 1, 'a')", f"DELETE FROM {zp} WHERE id = 1", f"UPDATE {zp} SET a = 5", f"SELECT * FROM {z} ORDER BY id")

    # DROP TABLE
    r = s.add(f"DROP TABLE {zp}")
    hard["DROP TABLE refused"] += not r["ok"]
    several(f"UPDATE {z} SET y = NULL")
    hard["DROP TABLE of a parent"] += s.add(f"DROP TABLE {zp}")["ok"]
    several(f"SELECT * FROM {z} ORDER BY id", f"CREATE TABLE {zp} (a INTEGER, b TEXT, PRIMARY KEY (a, b)) STRICT", f"INSERT INTO {z} VALUES (10, 1, 'a')", f"INSERT INTO {zp} VALUES (1, 'a')", f"INSERT INTO {z} VALUES (10, 1, 'a')",
            f"DROP TABLE {z}", f"DROP TABLE {zp}")
    for act, rows, name in [("", "(1, 2), (2, 1)", "DROP TABLE that points at itself"), (" ON DELETE RESTRICT", "(1, 2), (2, NULL)", "DROP TABLE that points at itself"),
                            (" ON DELETE RESTRICT", "(1, 1), (2, 1)", "DROP TABLE refused by RESTRICT"), (" ON DELETE RESTRICT", "(1, 1), (2, 2)", "DROP TABLE that points at itself")]:
        several(f"CREATE TABLE {z} (id INTEGER PRIMARY KEY, up INTEGER REFERENCES {z}{act}) STRICT", f"INSERT INTO {z} VALUES {rows}")
        r = s.add(f"DROP TABLE {z}")
        assert r["ok"] == (name != "DROP TABLE refused by RESTRICT"), (act, rows, r)
        hard[name] += 1
        several(f"SELECT * FROM {z} ORDER BY id" if not r["ok"] else "SELECT 1", f"UPDATE {z} SET up = NULL" if not r["ok"] else "SELECT 1", f"DROP TABLE IF EXISTS {z}")

    # a circle of two tables, each made and filled around the other, and dropped
    several(f"CREATE TABLE {z} (id INTEGER PRIMARY KEY, o INTEGER REFERENCES {zp}) STRICT", f"CREATE TABLE {zp} (id INTEGER PRIMARY KEY, o INTEGER REFERENCES {z}) STRICT", f"INSERT INTO {z} VALUES (1, NULL)", f"INSERT INTO {zp} VALUES (1, 1)",
            f"UPDATE {z} SET o = 1", f"DELETE FROM {z}", f"DELETE FROM {zp}", f"DROP TABLE {z}", f"UPDATE {z} SET o = 2", f"UPDATE {z} SET id = 2, o = NULL", f"UPDATE {z} SET o = NULL", f"DELETE FROM {zp}", f"DELETE FROM {z}", f"DROP TABLE {z}", f"DROP TABLE {zp}")


def check_state(s):
    for name in (s.p, s.c, s.s):
        s.add(f"SELECT * FROM {name} ORDER BY id", ordered=True)
    s.add(f"SELECT rowid, * FROM {s.g} ORDER BY rowid", ordered=True)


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
                if n % 10 == 9:
                    check_state(s)
            alter(s)
            alter(s)
        check_state(s)
        # what a key points at always being there is what the statements before are for
        assert not s.con.execute("PRAGMA foreign_key_check").fetchall()
        total += len(s.results)
        tables = [s.p, s.c, s.g, s.s, s.w, s.q, s.z, s.zp]
        corpus.append({"schema": i, "tables": tables, "results": s.results})
        write_luau(OUT, i, "fk_gen.py", tables, s.stmts)
    errors = write_json(OUT, corpus)
    none = [k for k, n in hard.items() if n == 0]
    if none:
        sys.exit("no statement came up for: " + ", ".join(none))
    print(f"{SCHEMAS + 1} schemas, {total} statements ({errors} errors in SQLite), SQLite {sqlite3.sqlite_version}")


main()
