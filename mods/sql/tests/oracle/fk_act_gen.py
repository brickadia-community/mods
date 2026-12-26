"""SQLite oracle for sql's foreign key actions: CASCADE, SET NULL, and SET DEFAULT on DELETE and
on UPDATE, on keys to a row id, a UNIQUE column, two columns, and the table itself, through three
tables, in a circle, onto a child's own row id, and in a table that joins two others; started by
DELETE, UPDATE, UPDATE ... FROM, INSERT OR REPLACE, UPDATE OR REPLACE, upserts under each OR mode,
and DROP TABLE, in and out of transactions; stopped by the child's own constraints, a RESTRICT
key further on, and a chain of rows that is too long; and ALTER TABLE on both sides. Writes the
same corpus format as gen.py.

usage: python -I fk_act_gen.py <out dir> [schemas] [forms per schema] [seed]

Each statement runs on SQLite as it is made, with foreign keys turned on. The hard cases are
counted from SQLite's answers, and the generator fails when one of them never came up. Left out,
as they differ on purpose: a statement after which SQLite keeps a row that points at nothing, as
an UPDATE OR REPLACE can and an upsert on a table with an ON UPDATE SET NULL key to itself; an
UPDATE OR REPLACE that it fails with a UNIQUE error of the changed table, which that mode never
gives; and a statement that needs a table whose key points at a dropped one. RESTRICT keys are only in the last table, as sql checks them before it runs any action,
where SQLite goes by which table was made last.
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

MODES = ["", "OR ABORT ", "OR FAIL ", "OR IGNORE ", "OR REPLACE ", "OR ROLLBACK "]
KINDS = ["CHECK", "NOT NULL", "UNIQUE", "FOREIGN KEY"]
BROKEN = "FOREIGN KEY constraint failed"
DEEP = "too many levels of trigger recursion"
ACTIONS = ["CASCADE", "SET NULL", "SET DEFAULT"]

# how often each hard case came up
hard = {}
for mode in MODES:
    for kind in KINDS:
        hard[f"UPDATE {mode}stopped by {kind} in an action"] = 0
    hard[f"UPDATE {mode}with an action"] = 0
    hard[f"upsert {mode}with an action"] = 0
    hard[f"upsert {mode}stopped in an action"] = 0
for kind in KINDS:
    hard[f"DELETE stopped by {kind} in an action"] = 0
    hard[f"INSERT OR REPLACE stopped by {kind} in an action"] = 0
for event in ["DELETE", "UPDATE"]:
    for action in ACTIONS:
        hard[f"ON {event} {action}"] = 0
for name in [
    "INSERT OR REPLACE with an action", "UPDATE OR REPLACE that removes the updated row", "REPLACE that brings back a collision", "OR FAIL undoes rows before a failed action",
    "OR ROLLBACK stays in the transaction", "a failure in a transaction", "UPDATE ... FROM with an action", "a row that an action removed first", "ON UPDATE through three tables",
    "ON DELETE through three tables", "a key of two columns with a NULL", "a key of two columns", "an action that sets a row id", "a row id that can't be NULL",
    "SET DEFAULT with a parent", "SET DEFAULT without a parent", "SET DEFAULT with no default", "a key that stays the same", "self reference with RETURNING", "RESTRICT after an action",
    "a circle of tables", "a table that joins two", "a query through a table that joins two", "a chain of 1,000 rows", "a chain of 1,001 rows", "DROP TABLE with CASCADE", "DROP TABLE with SET NULL", "DROP TABLE refused",
    "DROP TABLE that points at itself", "RENAME of a parent", "RENAME of a child", "ADD COLUMN with an action", "DROP COLUMN with its action", "a row that SQLite leaves broken", "two constraints broken at once",
]:
    hard[name] = 0


class Schema:
    """p (id, code, x, y, fav, v), the parent, which points back at c; c (id, pid, code, x, y, v),
    which points at p; g (name, c, v), which points at c; s (id, up, k, uk, v), which points at
    itself; h (id, v), whose row id points at p; e (p, s, v), which joins p and s; r (id, p, c, s),
    with RESTRICT keys; and the free names z1 to z3."""

    def __init__(self, i):
        self.i = i
        self.p, self.c, self.g, self.s, self.h, self.e, self.r = [f"{n}{i}" for n in "pcgsher"]
        self.z1, self.z2, self.z3 = f"za{i}", f"zb{i}", f"zc{i}"
        self.free = {self.z1, self.z2, self.z3}
        self.con = self.open()
        self.stmts = []
        self.results = []
        # the CHECK constraints of the tables that have one, as an error names them
        self.checks = {self.c: ["pid_own", "code_own", "v < 9"], self.g: ["c_own"], self.s: ["uk_own"]}

    def open(self):
        con = sqlite3.connect(":memory:", isolation_level=None)
        con.execute("PRAGMA foreign_keys = ON")
        return con

    def add(self, sql, params=None, ordered=False):
        if sql.startswith(("INSERT", "UPDATE", "DELETE")) and self.on_copy(sql)[1]:
            hard["a row that SQLite leaves broken"] += 1
            sql = "SELECT 1"
        had = self.con.in_transaction
        r = result(self.con, sql, params, ordered, not sql.startswith(("ALTER", "CREATE", "DROP")))
        if r["ok"]:
            # the statement's own rows
            r["all"] = r["changes"]
            r["changes"] = self.con.execute("SELECT changes()").fetchone()[0] if sql.startswith(("INSERT", "UPDATE", "DELETE", "WITH")) else 0
        elif had and sql.startswith(("INSERT", "UPDATE", "DELETE")) and r["error"].startswith(BROKEN):
            hard["a failure in a transaction"] += 1
        self.stmts.append((sql, params, ordered))
        self.results.append(r)
        return r

    def on_copy(self, sql):
        """What a statement would do: its error or None, and whether a row is left that points at
        nothing."""
        copy = self.open()
        copy.deserialize(self.con.serialize())
        copy.execute("PRAGMA foreign_keys = ON")
        why = None
        try:
            copy.execute(sql).fetchall()
        except sqlite3.Error as e:
            why = str(e)
        broken = copy.execute("PRAGMA foreign_key_check").fetchall()
        copy.close()
        return why, broken

    def rows(self, name):
        return self.con.execute(f"SELECT count(*) FROM {name}").fetchone()[0]

    def in_action(self, table, r):
        """The kind of constraint that failed in an action on another table than the statement's,
        or None."""
        if r["ok"]:
            return None
        for kind in KINDS:
            if r["error"].startswith(f"{kind} constraint failed"):
                name = r["error"].partition(": ")[2]
                mine = name in self.checks.get(table, []) if kind == "CHECK" else name.startswith(table + ".")
                return None if mine else kind
        return None

    def change(self, verb, mode, table, rest):
        sql = f"{verb} {mode}{rest}"
        if verb == "UPDATE" and mode == "OR REPLACE ":
            why = self.on_copy(sql)[0]
            if why and why.startswith(f"UNIQUE constraint failed: {table}."):
                return None
        had = self.con.in_transaction
        before = self.rows(table)
        r = self.add(sql)
        kind = self.in_action(table, r)
        if verb == "UPDATE":
            if kind:
                hard[f"UPDATE {mode}stopped by {kind} in an action"] += 1
                if mode == "OR ROLLBACK " and had:
                    assert self.con.in_transaction
                    hard["OR ROLLBACK stays in the transaction"] += 1
            elif r["ok"] and r["all"] > r["changes"]:
                hard[f"UPDATE {mode}with an action"] += 1
                if " FROM " in rest:
                    hard["UPDATE ... FROM with an action"] += 1
        elif mode == "OR REPLACE ":
            if kind and kind != "UNIQUE" or kind == "UNIQUE" and f"failed: {table}." not in r["error"]:
                hard[f"INSERT OR REPLACE stopped by {kind} in an action"] += 1
            elif r["ok"] and r["all"] > r["changes"] and self.rows(table) >= before - 1:
                hard["INSERT OR REPLACE with an action"] += 1
        return r

    def upsert(self, mode, table, head, do):
        r = self.add(f"INSERT {mode}{head}{do}")
        if self.in_action(table, r):
            hard[f"upsert {mode}stopped in an action"] += 1
        elif r["ok"] and r["all"] > r["changes"]:
            hard[f"upsert {mode}with an action"] += 1
        return r

    def keys(self, sql):
        return [r[0] if len(r) == 1 else r for r in self.con.execute(sql).fetchall()]

    def some(self, sql, others, right=0.8):
        """Mostly one of the keys sql gives, else one of others."""
        have = self.keys(sql)
        return rng.choice(have) if have and rng.random() < right else rng.choice(others)

    def setup(self):
        p, c, g, s, h, e, r, i = self.p, self.c, self.g, self.s, self.h, self.e, self.r, self.i

        def act(some=("CASCADE",) * 6 + ("SET NULL",) * 4 + ("SET DEFAULT",) * 2 + ("NO ACTION", None)):
            out = ""
            for event in rng.sample(["DELETE", "UPDATE"], 2):
                a = rng.choice(some)
                if a:
                    out += f" ON {event} {a}"
            return out

        def dflt(*values):
            v = rng.choice([None, None, *values])
            return "" if v is None else f" DEFAULT {v}"

        def own(col, *checks):
            """Now and then, a constraint on a key's column, which an action can break."""
            return rng.choice(["", "", "", " NOT NULL", " UNIQUE", *[f" CONSTRAINT {col}_own CHECK ({x})" for x in checks]])

        tables = [
            f"CREATE TABLE {p} (id INTEGER PRIMARY KEY, code TEXT UNIQUE, x INTEGER, y TEXT, fav INTEGER REFERENCES {c}{act()}, v INTEGER NOT NULL DEFAULT 1, UNIQUE (x, y)) STRICT",
            f"CREATE TABLE {c} (id INTEGER PRIMARY KEY, pid INTEGER{dflt(1, 2, 77)}{own('pid', 'pid < 9', 'pid <> 3')} REFERENCES {p}{act()}, "
            f"code TEXT{dflt(repr('a'), repr('zz'))}{own('code', 'length(code) < 4')} REFERENCES {p}(code){act()}, x INTEGER{dflt(1)}, y TEXT{dflt(repr('k'))}, "
            f"v INTEGER NOT NULL DEFAULT 1 CHECK (v < 9), FOREIGN KEY {'(x, y)' if i % 2 else '(y, x)'} REFERENCES {p}{'(x, y)' if i % 2 else '(y, x)'}{act()}) STRICT",
            f"CREATE TABLE {g} (name TEXT PRIMARY KEY, c INTEGER{dflt(1, 88)}{own('c', 'c < 30')} REFERENCES {c}{act()}, v INTEGER) STRICT",
            f"CREATE TABLE {s} (id INTEGER PRIMARY KEY, up INTEGER{dflt(1)} REFERENCES {s}{act()}, k TEXT UNIQUE, uk TEXT{dflt(repr('a'))}{own('uk', 'length(uk) < 4')} REFERENCES {s}(k){act()}, v INTEGER) STRICT",
            f"CREATE TABLE {h} (id INTEGER PRIMARY KEY REFERENCES {p}{act(['CASCADE'] * 6 + ['SET NULL', 'SET DEFAULT'])}, v INTEGER) STRICT",
            f"CREATE TABLE {e} (p INTEGER{dflt(2)} REFERENCES {p}{act(['CASCADE', 'CASCADE', 'SET NULL'])}, s INTEGER REFERENCES {s}{act(['CASCADE'])}, v INTEGER, PRIMARY KEY (p, s)) STRICT",
            f"CREATE TABLE {r} (id INTEGER PRIMARY KEY, p INTEGER REFERENCES {p}{act(['RESTRICT', None])}, c INTEGER REFERENCES {c}{act(['RESTRICT', 'RESTRICT', None])}, s INTEGER REFERENCES {s}{act(['RESTRICT', None])}) STRICT",
        ]
        for sql in tables:
            assert self.add(sql)["ok"], self.results[-1]
        # an index on a key, or on more than it
        if i % 3 == 0:
            assert self.add(f"CREATE INDEX {c}_pid ON {c} (pid)")["ok"]
            assert self.add(f"CREATE INDEX {s}_up ON {s} (up)")["ok"]
        f_fill(self)
        self.state()

    def state(self):
        """Every row of the seven tables, in one statement."""
        t = lambda col: f"coalesce({col}, '~')"  # noqa: E731
        parts = [(self.p, "id", ["code", "x", "y", "fav", "v"]), (self.c, "id", ["pid", "code", "x", "y", "v"]), (self.g, "rowid", ["name", "c", "v"]), (self.s, "id", ["up", "k", "uk", "v"]),
                 (self.h, "id", ["v"]), (self.e, "rowid", ["p", "s", "v"]), (self.r, "id", ["p", "c", "s"])]
        self.add(" UNION ALL ".join(f"SELECT '{name}', {row}, {' || 0 || '.join(map(t, cols))} FROM {name}" for name, row, cols in parts))


def values(rows):
    return ", ".join("(" + ", ".join(lit(v) for v in row) + ")" for row in rows)


def returning():
    return rng.choice(["", "", "", " RETURNING *", " RETURNING v"])


def cond():
    # on columns with no index, so that both engines change the rows in the same order
    return rng.choice([f"id = {rng.randint(1, 8)}", f"id = {rng.randint(1, 8)}", f"id = {rng.randint(1, 8)}", f"id > {rng.randint(1, 8)}", f"id IN ({rng.randint(1, 6)}, {rng.randint(1, 9)})", "v > 1", "id % 2 = 0", "1"])


def f_fill(s):
    """Puts rows back that the actions took, and takes some away when there are many."""
    p, c, g, u, h, e, r = s.p, s.c, s.g, s.s, s.h, s.e, s.r
    if s.rows(p) < 5:
        s.add(f"INSERT OR IGNORE INTO {p} (id, code, x, y, v) VALUES (1, 'a', 1, 'k', 1), (2, 'b', 1, 'm', 2), (3, 'c', 2, 'k', 3), (4, 'd', NULL, 'k', 1), (5, NULL, 3, 'k', 2), (6, 'f', 4, 'q', 1)")
    if s.rows(u) < 5:
        s.add(f"INSERT OR IGNORE INTO {u} (id, up, k, uk, v) VALUES (1, 1, 'a', 'a', 1), (2, 1, 'b', 'a', 2), (3, 2, 'c', 'b', 1), (4, 3, 'd', NULL, 3), (5, NULL, 'e', 'e', 1), (6, 2, NULL, 'c', 2)")
    for name, most in [(c, 14), (g, 10), (h, 8), (e, 12), (p, 16), (u, 16)]:
        if s.rows(name) > most:
            s.add(f"DELETE FROM {r}")
            s.add(f"DELETE FROM {name} WHERE rowid % 3 > 0")
    ps, us = f"SELECT id FROM {p}", f"SELECT id FROM {u}"
    for _ in range(4):
        if s.rows(c) < 8:
            f_insert_c(s, "OR IGNORE ")
    cs = f"SELECT id FROM {c}"
    if s.rows(g) < 5:
        s.add(f"INSERT OR IGNORE INTO {g} VALUES {values([[n, s.some(cs, [None], 0.95), rng.randint(1, 3)] for n in rng.sample(['g1', 'g2', 'g3', 'g4', 'g5', 'g6'], 4)])}")
    if s.rows(h) < 3 and s.rows(p):
        s.add(f"INSERT OR IGNORE INTO {h} VALUES {values([[s.some(ps, [1], 1), 1] for _ in range(3)])}")
    if s.rows(e) < 6 and s.rows(p) and s.rows(u):
        s.add(f"INSERT OR IGNORE INTO {e} VALUES {values([[s.some(ps, [1], 1), s.some(us, [1], 1), rng.randint(1, 3)] for _ in range(4)])}")
    if s.rows(r) < 2:
        s.add(f"INSERT INTO {r} (p, c, s) VALUES {values([[s.some(ps, [None], 0.3), s.some(cs, [None], 0.6), s.some(us, [None], 0.3)]])}")
    if s.rows(p) and s.rows(c) and rng.random() < 0.6:
        s.add(f"UPDATE {p} SET fav = {lit(s.some(cs, [None], 0.9))} WHERE id = {s.some(ps, [1], 1)}")


def f_insert_c(s, mode=None):
    x, y = s.some(f"SELECT x, y FROM {s.p}", [(None, "k"), (9, None)], 0.8)
    if x is None or y is None:
        hard["a key of two columns with a NULL"] += 1
    row = [s.some(f"SELECT id FROM {s.p}", [None, 77], 0.85), s.some(f"SELECT code FROM {s.p}", [None, "zz"], 0.85), x, y, rng.choice([1, 1, 2, 3, 8])]
    s.change("INSERT", rng.choice(MODES) if mode is None else mode, s.c, f"INTO {s.c} (pid, code, x, y, v) VALUES {values([row])}{returning() if mode is None else ''}")


def f_insert_p(s):
    """Mostly rows that collide with others."""
    row = [s.some(f"SELECT id FROM {s.p}", [None, 7, 8, 9], 0.6), s.some(f"SELECT code FROM {s.p}", ["n1", "n2", None], 0.4), rng.choice([1, 2, 3, 4, None]), rng.choice(["k", "m", "q", "r"]), rng.randint(1, 3)]
    s.change("INSERT", rng.choice(["OR REPLACE "] * 5 + MODES), s.p, f"INTO {s.p} (id, code, x, y, v) VALUES {values([row] + ([[None, 'n3', 8, 'k', 1]] if rng.random() < 0.2 else []))}{returning()}")


def f_insert_s(s):
    i = s.some(f"SELECT id FROM {s.s}", [None, 7, 8, 9], 0.6)
    k = s.some(f"SELECT k FROM {s.s}", ["n1", "n2", None], 0.5)
    row = [i, s.some(f"SELECT id FROM {s.s}", [None, i], 0.6), k, s.some(f"SELECT k FROM {s.s}", [None, k], 0.6), rng.randint(1, 3)]
    ret = returning()
    r = s.change("INSERT", rng.choice(["OR REPLACE "] * 5 + MODES), s.s, f"INTO {s.s} VALUES {values([row])}{ret}")
    if r["ok"] and ret and r["all"] > r["changes"]:
        hard["self reference with RETURNING"] += 1


def deleted(s, table, r):
    kind = s.in_action(table, r)
    if kind:
        hard[f"DELETE stopped by {kind} in an action"] += 1


def f_delete(s):
    name = rng.choice([s.p, s.p, s.p, s.s, s.s, s.c, s.c])
    ids = s.keys(f"SELECT id FROM {name}")
    where = cond()
    hit = s.keys(f"SELECT id FROM {name} WHERE {where}")
    ret = returning()
    r = s.add(f"DELETE FROM {name} WHERE {where}{ret}")
    deleted(s, name, r)
    if r["ok"] and r["changes"] < len(hit):
        hard["a row that an action removed first"] += 1
    if r["ok"] and r["all"] > r["changes"]:
        if name == s.s and ret:
            hard["self reference with RETURNING"] += 1
        if name == s.p and len(ids) > s.rows(name) + r["changes"]:
            hard["a circle of tables"] += 1


def psets():
    return ", ".join(rng.sample([
        rng.choice(["id = id", "id = id + 10", "id = id + 1", "id = 1", "id = 6 - id", "id = id + 20"]),
        rng.choice(["code = code", "code = 'a'", "code = code || 'x'", "code = NULL", "code = 'n' || id", "code = code || 'xyz'"]),
        rng.choice(["x = x", "x = x + 1", "y = 'm'", "x = 1, y = 'k'", "y = y || 'q'", "x = NULL", "x = x + 5"]),
        rng.choice(["v = v + 1", "v = NULL", "fav = NULL"]),
    ], rng.choice([1, 1, 2])))


def f_update_p(s):
    s.change("UPDATE", rng.choice(MODES), s.p, f"{s.p} SET {psets()} WHERE {cond()}{returning()}")


def f_update_s(s):
    ret = returning()
    r = s.change("UPDATE", rng.choice(MODES), s.s, f"{s.s} SET " + rng.choice([
        "id = id + 1", "id = id + 10", "id = 20", "id = 1", "k = k || 'x'", "k = k || 'xyz'", "k = 'a'", "k = NULL", "id = id", "k = k", "up = id", "id = id + 10, k = k || 'y'", "id = 2, k = 'b'", "id = id + 10, up = id", "uk = k",
    ]) + f" WHERE {cond()}{ret}")
    if r and r["ok"] and ret and r["all"] > r["changes"]:
        hard["self reference with RETURNING"] += 1


def f_update_c(s):
    s.change("UPDATE", rng.choice(MODES), s.c, f"{s.c} SET " + rng.choice(["id = id + 10", "id = id + 40", "id = id + 1", "id = 3", "pid = pid + 1", "code = 'a'", "x = 1, y = 'k'", "id = id", "id = id + 10, pid = 1"]) + f" WHERE {cond()}{returning()}")


def f_update_from(s):
    t = rng.choice([s.p, s.s, s.c])
    s.change("UPDATE", rng.choice(MODES), t, f"{t} SET id = x.n FROM (SELECT max(id) + 1 AS n FROM {t}) AS x WHERE {t}.id = {rng.randint(1, 6)}")


def f_upsert(s):
    mode = rng.choice(MODES)
    if rng.random() < 0.7:
        i = s.some(f"SELECT id FROM {s.p}", [21, 22], 0.9)
        do = rng.choice(["id = id + 30", "code = 'u' || id", "code = code || 'xyz'", "x = 7, y = 'k'", "id = id + 30, code = NULL", "id = 1"])
        s.upsert(mode, s.p, f"INTO {s.p} (id, v) VALUES ({i}, 1) ON CONFLICT (id) DO UPDATE SET ", do + returning())
    else:
        k = s.some(f"SELECT k FROM {s.s} WHERE k IS NOT NULL", ["n1", "n2"], 0.9)
        s.upsert(mode, s.s, f"INTO {s.s} (k) VALUES ({lit(k)}), ('n3') ON CONFLICT (k) DO UPDATE SET ", rng.choice(["id = id + 30", "k = k || 'y'", "k = NULL", "id = id + 30, k = k || 'xyz'"]) + returning())


CHANGES = [(f_insert_c, 5), (f_insert_p, 12), (f_insert_s, 8), (f_delete, 16), (f_update_p, 18), (f_update_s, 12), (f_update_c, 8), (f_update_from, 4), (f_upsert, 12)]


def f_transaction(s):
    s.add("BEGIN")
    for _ in range(rng.randint(2, 4)):
        rng.choices([f for f, _ in CHANGES], [n for _, n in CHANGES])[0](s)
        if rng.random() < 0.4 and s.con.in_transaction:
            s.add("SAVEPOINT q")
            rng.choice([f_update_p, f_delete, f_update_s])(s)
            if s.con.in_transaction:
                s.add(rng.choice(["ROLLBACK TO q", "RELEASE q"]))
        s.state()
    s.add(rng.choice(["COMMIT", "COMMIT", "ROLLBACK"]))


FORMS = CHANGES + [(f_transaction, 8)]


# --- ALTER TABLE -----------------------------------------------------------------------------

def alter(s):
    """Changes a parent and a child whose key has actions, and runs the actions after each."""
    q, w = s.z1, s.z2
    for on in ["ON DELETE CASCADE ON UPDATE CASCADE", "ON DELETE SET NULL ON UPDATE SET DEFAULT", "ON UPDATE CASCADE ON DELETE SET DEFAULT"]:
        assert s.add(f"CREATE TABLE {q} (id INTEGER PRIMARY KEY, a TEXT UNIQUE, b INTEGER) STRICT")["ok"]
        assert s.add(f"CREATE TABLE {w} (id INTEGER PRIMARY KEY, a TEXT DEFAULT 'c' CHECK (a <> 'no') REFERENCES {q}(a) {on}, t INTEGER) STRICT")["ok"]
        qn, wn, key = q, w, "a"

        def rows():
            s.add(f"INSERT OR IGNORE INTO {qn} VALUES (1, 'a', 1), (2, 'b', 2), (3, 'c', 3)")
            s.add(f"INSERT OR REPLACE INTO {wn} (id, a) VALUES (1, 'a'), (2, 'b'), (3, 'b'), (4, NULL), (5, 'c')")
            s.add(f"UPDATE {qn} SET {key} = 'x' WHERE id = 1")
            s.add(f"UPDATE {qn} SET {key} = 'no' WHERE id = 2")
            s.add(f"DELETE FROM {qn} WHERE id = 2")
            s.add(f"SELECT * FROM {wn} ORDER BY id", ordered=True)
            s.add(f"SELECT * FROM {qn} ORDER BY id", ordered=True)
            s.add(f"DELETE FROM {wn} WHERE id = 5")
            s.add(f"DELETE FROM {qn}")

        rows()
        s.add(f"ALTER TABLE {qn} RENAME TO {s.z3}")
        qn = s.z3
        hard["RENAME of a parent"] += 1
        rows()
        s.add(f"ALTER TABLE {qn} RENAME COLUMN a TO [the key]")
        key = "[the key]"
        rows()
        s.add(f"ALTER TABLE {wn} RENAME COLUMN a TO b")
        s.add(f"ALTER TABLE {wn} RENAME COLUMN b TO a")
        s.add(f"ALTER TABLE {wn} RENAME TO {q}")
        wn = q
        hard["RENAME of a child"] += 1
        rows()
        for n, extra in enumerate(["ON DELETE CASCADE", "ON DELETE SET NULL ON UPDATE CASCADE"]):
            assert s.add(f"ALTER TABLE {wn} ADD COLUMN n{n} INTEGER REFERENCES {qn} {extra}")["ok"]
            hard["ADD COLUMN with an action"] += 1
            s.add(f"INSERT INTO {qn} VALUES (7, 'g', 1), (8, 'h', 1)")
            s.add(f"INSERT INTO {wn} (id, n{n}) VALUES (7, 7), (8, 8), (9, NULL)")
            s.add(f"UPDATE {qn} SET id = 9 WHERE id = 7")
            s.add(f"DELETE FROM {qn} WHERE id IN (8, 9)")
            s.add(f"SELECT * FROM {wn} ORDER BY id", ordered=True)
            s.add(f"DELETE FROM {wn}")
            s.add(f"DELETE FROM {qn}")
        assert s.add(f"ALTER TABLE {wn} DROP COLUMN n0")["ok"]
        assert s.add(f"ALTER TABLE {wn} DROP COLUMN a")["ok"]
        hard["DROP COLUMN with its action"] += 1
        s.add(f"INSERT INTO {qn} VALUES (7, 'g', 1), (8, 'h', 1)")
        s.add(f"INSERT INTO {wn} (id, n1) VALUES (7, 7), (8, 8)")
        s.add(f"UPDATE {qn} SET id = 9, [the key] = 'j' WHERE id = 7")
        s.add(f"DELETE FROM {qn} WHERE id = 8")
        s.add(f"SELECT * FROM {wn} ORDER BY id", ordered=True)
        s.add(f"DROP TABLE {qn}")
        s.add(f"SELECT * FROM {wn} ORDER BY id", ordered=True)
        s.add(f"DROP TABLE {wn}")


# --- hand-picked -----------------------------------------------------------------------------

def several(s, *sqls):
    for sql in sqls:
        last = s.add(sql, None, sql.startswith("SELECT"))
    return last


def state(s, *names):
    for n in names:
        s.add(f"SELECT rowid AS r, * FROM {n} ORDER BY rowid", None, True)


def tried(s, *sqls, tables=None):
    """Each statement by itself, undone."""
    out = []
    for sql in sqls:
        s.add("BEGIN")
        r = s.add(sql)
        r["skipped"] = r["sql"] != sql
        state(s, *(tables or (s.z1, s.z2)))
        open_still = s.add("ROLLBACK")["ok"]
        if sql.startswith("UPDATE OR ROLLBACK") and s.in_action(s.z1, r):
            assert open_still, sql
            hard["OR ROLLBACK stays in the transaction"] += 1
        out.append(r)
    return out


def each_action(s, event):
    """Each action of one event, each default, each constraint of the child that it can break, and
    each way to change the parent, alone and in OR modes."""
    z1, z2 = s.z1, s.z2
    for action, default, own in [(a, d, o) for a in ACTIONS for d in (["", " DEFAULT 3", " DEFAULT 9"] if a == "SET DEFAULT" else [""]) for o in ["", " NOT NULL", " CHECK (a < 7 AND a <> 3)", " UNIQUE"]]:
        several(s, f"CREATE TABLE {z1} (id INTEGER PRIMARY KEY, k TEXT UNIQUE, v INTEGER) STRICT",
                f"CREATE TABLE {z2} (id INTEGER PRIMARY KEY, a INTEGER{default}{own} REFERENCES {z1} ON {event} {action}, v INTEGER) STRICT",
                f"INSERT INTO {z1} VALUES (1, 'a', 1), (2, 'b', 2), (3, 'c', 3), (4, 'd', 4)",
                f"INSERT INTO {z2} VALUES (1, 1, 1), (2, 2, 1), (4, 4, 5)" + ("" if own in (" UNIQUE", " NOT NULL") else ", (5, NULL, 1)") + ("" if own == " UNIQUE" else ", (3, 1, 1)"))
        sqls = [f"DELETE FROM {z1} WHERE id = 1", f"DELETE FROM {z1} WHERE id < 3 RETURNING *", f"DELETE FROM {z1}", f"INSERT OR REPLACE INTO {z1} VALUES (1, 'x', 5)", f"INSERT OR REPLACE INTO {z1} VALUES (9, 'a', 5)", f"INSERT OR REPLACE INTO {z1} VALUES (1, 'b', 5)",
                f"UPDATE {z1} SET id = id WHERE id = 1", f"UPDATE {z1} SET v = 0"] if event == "DELETE" else [f"DELETE FROM {z1} WHERE id = 1"]
        for mode in MODES if event == "UPDATE" else []:
            sqls += [f"UPDATE {mode}{z1} SET id = {v}" for v in ["6 WHERE id = 1", "8 WHERE id = 1", "id + 10", "2 WHERE id = 1", "id + 5 WHERE id > 2 RETURNING id"]]
            sqls += [f"INSERT {mode}INTO {z1} VALUES ({v}) ON CONFLICT (id) DO UPDATE SET id = id + 5" for v in ["1, 'q', 1", "7, 'q', 1), (2, 'r', 1"]]
        sqls += [f"UPDATE {z1} SET id = 5 - id", f"UPDATE {z1} SET id = 1 WHERE id = 4"] if event == "UPDATE" else []
        for sql, r in zip(sqls, tried(s, *sqls)):
            if r["skipped"]:
                continue
            if r["ok"] and r.get("all", 0) > r["changes"]:
                hard[f"ON {event} {action}"] += 1
                if sql.startswith("UPDATE"):
                    hard[f"UPDATE {sql[7:sql.index(z1)]}with an action"] += 1
                elif "ON CONFLICT" in sql:
                    hard[f"upsert {sql[7:sql.index('INTO')]}with an action"] += 1
                if default == " DEFAULT 3":
                    hard["SET DEFAULT with a parent"] += 1
                elif action == "SET DEFAULT" and not default:
                    hard["SET DEFAULT with no default"] += 1
            if not r["ok"]:
                kind = s.in_action(z1, r)
                if default == " DEFAULT 9" and kind == "FOREIGN KEY":
                    hard["SET DEFAULT without a parent"] += 1
                if sql.startswith("DELETE") and kind:
                    hard[f"DELETE stopped by {kind} in an action"] += 1
                elif sql.startswith("INSERT OR REPLACE") and "ON CONFLICT" not in sql and kind:
                    hard[f"INSERT OR REPLACE stopped by {kind} in an action"] += 1
                elif "ON CONFLICT" in sql and kind:
                    hard[f"upsert {sql[7:sql.index('INTO')]}stopped in an action"] += 1
                elif sql.startswith("UPDATE") and kind:
                    mode = sql[7:sql.index(z1)]
                    hard[f"UPDATE {mode}stopped by {kind} in an action"] += 1
                    if mode == "OR FAIL " and "id + " in sql:
                        hard["OR FAIL undoes rows before a failed action"] += 1
            elif "SET id = id WHERE" in sql:
                hard["a key that stays the same"] += 1
        r = several(s, f"DROP TABLE {z1}")
        if r["ok"] and event == "DELETE":
            hard[f"DROP TABLE with {'CASCADE' if action == 'CASCADE' else 'SET NULL'}"] += 1
        hard["DROP TABLE refused"] += not r["ok"]
        state(s, z2)
        several(s, f"DROP TABLE {z2}", f"DROP TABLE IF EXISTS {z1}")


def shapes(s):
    """How an action is written, and the shapes of tables: three in a row, keys of two columns, a
    table that points at itself, a circle, a table that joins two, and long chains of rows."""
    z1, z2, z3 = s.z1, s.z2, s.z3

    # how an action is written
    several(s, f"CREATE TABLE {z1} (id INTEGER PRIMARY KEY, a TEXT) STRICT")
    for on in ["ON DELETE SET", "ON DELETE SET CASCADE", "ON DELETE NULL", "ON DELETE DEFAULT", "ON CASCADE", "ON DELETE CASCADES", "ON UPDATE SET NOTHING", "ON DELETE NO", "ON DELETE SET 'NULL'"]:
        assert not several(s, f"CREATE TABLE {z2} (a INTEGER REFERENCES {z1} {on}) STRICT")["ok"], on
    for on in ["on delete cascade", "ON DELETE CASCADE ON DELETE SET NULL", "ON DELETE SET NULL ON DELETE NO ACTION", "ON UPDATE SET DEFAULT ON DELETE SET DEFAULT NOT NULL", "ON DELETE CASCADE MATCH SIMPLE ON UPDATE CASCADE DEFERRABLE"]:
        assert several(s, f"CREATE TABLE {z2} (a INTEGER REFERENCES {z1} {on}) STRICT")["ok"], on
        several(s, f"INSERT INTO {z1} VALUES (1, 'a'), (2, 'b')", f"INSERT INTO {z2} VALUES (1), (2)", f"DELETE FROM {z1} WHERE id = 1")
        state(s, z1, z2)
        several(s, f"UPDATE {z1} SET id = 5 WHERE id = 2")
        state(s, z1, z2)
        several(s, f"DROP TABLE {z2}", f"DELETE FROM {z1}")
    several(s, f"DROP TABLE {z1}")

    # three tables, with each way that the last one can stop the first
    for on, last, name in [("ON DELETE CASCADE ON UPDATE CASCADE", last, name) for last, name in [
            ("ON DELETE CASCADE ON UPDATE CASCADE", None), ("ON DELETE SET NULL ON UPDATE SET NULL", None), ("", None), ("ON DELETE RESTRICT ON UPDATE RESTRICT", "RESTRICT after an action")]]:
        several(s, f"CREATE TABLE {z1} (id INTEGER PRIMARY KEY, v INTEGER) STRICT", f"CREATE TABLE {z2} (id INTEGER PRIMARY KEY REFERENCES {z1} {on}, v INTEGER) STRICT",
                f"CREATE TABLE {z3} (id INTEGER PRIMARY KEY, b INTEGER REFERENCES {z2} {last}) STRICT",
                f"INSERT INTO {z1} VALUES (1, 1), (2, 1), (3, 1)", f"INSERT INTO {z2} VALUES (1, 1), (2, 1)", f"INSERT INTO {z3} VALUES (1, 1), (2, 1), (3, 2), (4, NULL)")
        for sql in [f"DELETE FROM {z1} WHERE id = 1", f"DELETE FROM {z1}", f"DELETE FROM {z1} WHERE id = 3", f"UPDATE {z1} SET id = id + 10", f"UPDATE {z1} SET id = 4 - id", f"UPDATE {z1} SET id = 9 WHERE id = 2 RETURNING *", f"INSERT OR REPLACE INTO {z1} VALUES (2, 2)", f"DELETE FROM {z2} WHERE id = 1",
                    f"UPDATE OR FAIL {z1} SET id = id + 10", f"UPDATE OR REPLACE {z1} SET id = 2 WHERE id = 3", f"UPDATE OR REPLACE {z1} SET id = 1 WHERE id = 2"]:
            r = tried(s, sql, tables=(z1, z2, z3))[0]
            if r["ok"] and r.get("all", 0) >= 3 * r["changes"] > 0:
                hard["an action that sets a row id" if sql.startswith("UPDATE") else "ON DELETE through three tables"] += 1
                hard["ON UPDATE through three tables"] += sql.startswith("UPDATE")
            elif not r["ok"] and name:
                hard[name] += 1
        several(s, f"DROP TABLE {z3}", f"DROP TABLE {z2}", f"DROP TABLE {z1}")
    for action in ["SET NULL", "SET DEFAULT"]:
        several(s, f"CREATE TABLE {z1} (id INTEGER PRIMARY KEY) STRICT", f"CREATE TABLE {z2} (id INTEGER PRIMARY KEY REFERENCES {z1} ON DELETE {action}) STRICT", f"INSERT INTO {z1} VALUES (1)", f"INSERT INTO {z2} VALUES (1)")
        r = several(s, f"DELETE FROM {z1}")
        hard["a row id that can't be NULL"] += not r["ok"]
        several(s, f"DROP TABLE {z2}", f"DROP TABLE {z1}")

    # two constraints broken at once: by one row, by two, and by those of two tables
    for own, own3 in [("NOT NULL CHECK (a IS NOT NULL AND a < 7)", "NOT NULL"), ("CHECK (a < 7) UNIQUE", "UNIQUE"), ("UNIQUE", "CHECK (a < 7)"), ("", "CHECK (a < 7) NOT NULL"), ("NOT NULL UNIQUE", "")]:
        for on in ["ON DELETE SET NULL ON UPDATE CASCADE", "ON DELETE SET DEFAULT ON UPDATE SET DEFAULT", "ON DELETE SET DEFAULT ON UPDATE SET NULL"]:
            several(s, f"CREATE TABLE {z1} (id INTEGER PRIMARY KEY, k TEXT UNIQUE) STRICT", *[f"CREATE TABLE {z} (id INTEGER PRIMARY KEY, a INTEGER DEFAULT 9 {o} REFERENCES {z1} {on}) STRICT" for z, o in [(z2, own), (z3, own3)]],
                    f"INSERT INTO {z1} VALUES (1, 'a'), (2, 'b'), (3, 'c')", *[f"INSERT INTO {z} VALUES (1, 1), (2, 2)" for z in (z2, z3)])
            sqls = [f"DELETE FROM {z1}", f"DELETE FROM {z1} WHERE id = 1", f"INSERT OR REPLACE INTO {z1} VALUES (1, 'b')", *[f"UPDATE {mode}{z1} SET id = id + {n}" for mode in MODES for n in (8, 1)]]
            for sql, r in zip(sqls, tried(s, *sqls, tables=(z1, z2, z3))):
                hard["two constraints broken at once"] += s.in_action(z1, r) is not None
            several(s, f"DROP TABLE {z3}", f"DROP TABLE {z2}", f"DROP TABLE {z1}")

    # a key of two columns, NULLs in it, and one that shares a column with another
    for on in ["ON DELETE CASCADE ON UPDATE CASCADE", "ON DELETE SET NULL ON UPDATE SET NULL", "ON DELETE SET DEFAULT ON UPDATE SET DEFAULT"]:
        several(s, f"CREATE TABLE {z1} (id INTEGER PRIMARY KEY, a INTEGER UNIQUE, b TEXT, UNIQUE (b, a)) STRICT",
                f"CREATE TABLE {z2} (id INTEGER PRIMARY KEY, a INTEGER DEFAULT 3 REFERENCES {z1}(a) ON UPDATE SET NULL, b TEXT DEFAULT 'c', FOREIGN KEY (a, b) REFERENCES {z1}(a, b) {on}) STRICT",
                f"INSERT INTO {z1} VALUES (1, 1, 'a'), (2, 2, 'b'), (3, 3, 'c'), (4, NULL, 'd'), (5, 5, NULL)", f"INSERT INTO {z2} VALUES (1, 1, 'a'), (2, 2, 'b'), (3, 1, NULL), (4, NULL, 'd'), (5, NULL, NULL), (6, 2, 'b')")
        for r in tried(s, *[f"UPDATE {z1} SET {v}" for v in ["b = 'x' WHERE id = 1", "b = NULL WHERE id = 1", "a = NULL WHERE id = 1", "a = 9 WHERE id = 2", "a = a, b = b", "a = 9, b = 'z' WHERE id = 2", "b = b || 'x'", "a = a + 10"]],
                        *[f"DELETE FROM {z1} WHERE {w}" for w in ["id = 1", "id = 2", "id > 3", "1"]], f"INSERT OR REPLACE INTO {z1} VALUES (1, 2, 'b')", f"INSERT OR REPLACE INTO {z1} VALUES (9, 2, 'b')", f"UPDATE OR REPLACE {z1} SET a = 2, b = 'b' WHERE id = 1"):
            hard["a key of two columns"] += r["ok"] and r.get("all", 0) > r["changes"]
        several(s, f"DROP TABLE {z2}", f"DROP TABLE {z1}")

    # a table that points at itself: rows that go with others, their RETURNING, and OR REPLACE,
    # whose actions reach the row that is changed
    for on in ["ON DELETE CASCADE ON UPDATE CASCADE", "ON DELETE SET NULL ON UPDATE SET NULL", "ON DELETE SET DEFAULT ON UPDATE SET DEFAULT", "ON DELETE CASCADE", "ON UPDATE CASCADE", "ON DELETE RESTRICT ON UPDATE CASCADE"]:
        several(s, f"CREATE TABLE {z1} (id INTEGER PRIMARY KEY, up INTEGER DEFAULT 5 REFERENCES {z1} {on}, k TEXT UNIQUE) STRICT", f"INSERT INTO {z1} VALUES (1, NULL, 'a'), (2, 1, 'b'), (3, 2, 'c'), (4, 4, 'd'), (5, 5, 'e'), (6, 1, 'f')")
        sqls = [f"DELETE FROM {z1} WHERE id = 1 RETURNING *", f"DELETE FROM {z1} RETURNING id", f"DELETE FROM {z1} WHERE id = 4", f"DELETE FROM {z1} WHERE id IN (2, 3) RETURNING *", f"UPDATE {z1} SET id = 10 WHERE id = 1 RETURNING *",
                f"UPDATE {z1} SET id = id + 1", f"UPDATE {z1} SET id = id + 10 RETURNING *", f"UPDATE {z1} SET id = 9 WHERE id = 4 RETURNING *", f"UPDATE {z1} SET id = 9, up = 9 WHERE id = 4", f"UPDATE {z1} SET id = 7 - id WHERE id > 0",
                f"INSERT OR REPLACE INTO {z1} VALUES (1, 1, 'z') RETURNING *", f"INSERT OR REPLACE INTO {z1} VALUES (1, NULL, 'b')", f"INSERT OR REPLACE INTO {z1} VALUES (7, 1, 'a')", f"INSERT OR REPLACE INTO {z1} VALUES (2, 1, 'q'), (3, 2, 'r')"]
        replaced = [f"UPDATE OR REPLACE {z1} SET {v}" for v in ["id = 1 WHERE id = 2", "k = 'a' WHERE id = 2", "k = 'a' WHERE id = 3", "k = 'a', up = 3 WHERE id = 2", "id = 1 WHERE id = 3 RETURNING *", "id = 4 WHERE id = 1", "id = id + 1", "k = 'b', id = 6 WHERE id = 1", "k = 'd'"]]
        done = tried(s, *sqls, *replaced, tables=(z1,))
        for sql, r in zip(sqls + replaced, done):
            if r["ok"] and sql in replaced and r["changes"] == 0 and not r["skipped"]:
                hard["UPDATE OR REPLACE that removes the updated row"] += 1
            elif r["ok"] and "RETURNING" in sql and r["all"] > r["changes"]:
                hard["self reference with RETURNING"] += 1
        r = several(s, f"DROP TABLE {z1}")
        hard["DROP TABLE that points at itself"] += 1
        several(s, f"DROP TABLE IF EXISTS {z1}" if r["ok"] else f"UPDATE {z1} SET up = NULL", f"DROP TABLE IF EXISTS {z1}")

    # an action of OR REPLACE that brings back a collision
    several(s, f"CREATE TABLE {z1} (id INTEGER PRIMARY KEY, a INTEGER UNIQUE, up INTEGER UNIQUE DEFAULT 5 REFERENCES {z1}(a) ON DELETE SET DEFAULT) STRICT", f"INSERT INTO {z1} VALUES (1, 1, NULL), (2, 2, 1), (3, 5, NULL)")
    for r in tried(s, f"INSERT OR REPLACE INTO {z1} VALUES (9, 1, 5)", f"INSERT OR REPLACE INTO {z1} VALUES (1, 9, 5)", f"INSERT OR REPLACE INTO {z1} VALUES (1, 2, 5)", f"INSERT OR REPLACE INTO {z1} VALUES (2, 1, 1)", tables=(z1,)):
        hard["REPLACE that brings back a collision"] += not r["ok"] and r["error"].startswith("UNIQUE")
    several(s, f"DROP TABLE {z1}")

    # a circle of two tables
    several(s, f"CREATE TABLE {z1} (id INTEGER PRIMARY KEY, o INTEGER REFERENCES {z2} ON DELETE CASCADE ON UPDATE CASCADE) STRICT", f"CREATE TABLE {z2} (id INTEGER PRIMARY KEY, o INTEGER REFERENCES {z1} ON DELETE CASCADE ON UPDATE CASCADE) STRICT",
            f"INSERT INTO {z1} VALUES (1, NULL), (2, NULL), (3, NULL)", f"INSERT INTO {z2} VALUES (1, 2), (2, 3), (3, 1)", f"UPDATE {z1} SET o = id")
    for r in tried(s, f"DELETE FROM {z1} WHERE id = 1", f"DELETE FROM {z2}", f"UPDATE {z1} SET id = id + 10", f"UPDATE {z1} SET id = 9, o = NULL WHERE id = 1", f"INSERT OR REPLACE INTO {z1} VALUES (1, 1)", f"UPDATE {z2} SET id = 4 - id WHERE id <> 2"):
        hard["a circle of tables"] += r["ok"] and r["all"] > r["changes"]
    several(s, f"DROP TABLE {z1}")
    state(s, z2)
    several(s, f"DROP TABLE {z2}")

    # a table that joins two others, from both sides
    several(s, f"CREATE TABLE {z1} (id INTEGER PRIMARY KEY, name TEXT) STRICT", f"CREATE TABLE {z2} (id INTEGER PRIMARY KEY, title TEXT) STRICT",
            f"CREATE TABLE {z3} (student_id INTEGER REFERENCES {z1} ON DELETE CASCADE, course_id INTEGER REFERENCES {z2} ON DELETE CASCADE ON UPDATE CASCADE, grade INTEGER, PRIMARY KEY (student_id, course_id)) STRICT",
            f"INSERT INTO {z1} VALUES (1, 'a'), (2, 'b'), (3, 'c')", f"INSERT INTO {z2} VALUES (1, 'x'), (2, 'y'), (3, 'z')", f"INSERT INTO {z3} VALUES (1, 1, 5), (1, 2, 4), (2, 1, 3), (3, 3, 2), (2, 3, 1)")
    for r in tried(s, f"DELETE FROM {z1} WHERE id = 1", f"DELETE FROM {z2} WHERE id = 1", f"DELETE FROM {z2}", f"UPDATE {z2} SET id = id + 5", f"UPDATE {z2} SET id = 4 - id WHERE id <> 2", f"UPDATE {z1} SET id = 9 WHERE id = 1", f"INSERT OR REPLACE INTO {z1} VALUES (1, 'q')", tables=(z1, z2, z3)):
        hard["a table that joins two"] += r["ok"] and r["all"] > r["changes"]
    # more of both, then what such a table is asked: from either side, counts, and a pair added once
    count = "WITH RECURSIVE k(i) AS (SELECT 4 UNION ALL SELECT i + 1 FROM k WHERE i < 40)"
    several(s, f"{count} INSERT INTO {z1} SELECT i, 's' || i FROM k", f"INSERT INTO {z1} VALUES (50, 'none')", f"{count} INSERT INTO {z2} SELECT i, 'c' || i FROM k", f"{count} INSERT INTO {z3} SELECT i, 4 + i * j % 9, j FROM k, (SELECT 1 AS j UNION SELECT 2 UNION SELECT 5) WHERE 1 ORDER BY i, j ON CONFLICT DO NOTHING")
    for sql in [f"SELECT b.title, j.grade FROM {z3} AS j JOIN {z2} AS b ON b.id = j.course_id WHERE j.student_id = 7", f"SELECT a.name, j.grade FROM {z3} AS j JOIN {z1} AS a ON a.id = j.student_id WHERE j.course_id = 5",
                f"SELECT name FROM {z1} WHERE id IN (SELECT student_id FROM {z3} WHERE course_id = 5)", f"SELECT title FROM {z2} WHERE id IN (SELECT course_id FROM {z3} WHERE student_id = 7)",
                f"SELECT name FROM {z1} WHERE id IN (SELECT student_id FROM {z3} WHERE course_id = 5) AND id IN (SELECT student_id FROM {z3} WHERE course_id = 8)", f"SELECT name FROM {z1} WHERE id NOT IN (SELECT student_id FROM {z3})",
                f"SELECT b.title, count(j.student_id), avg(j.grade) FROM {z2} AS b LEFT JOIN {z3} AS j ON j.course_id = b.id GROUP BY b.id", f"SELECT a.name, count(j.course_id) FROM {z1} AS a LEFT JOIN {z3} AS j ON j.student_id = a.id GROUP BY a.id"]:
        assert len(several(s, sql + " ORDER BY 1")["rows"]) > 0, sql
        hard["a query through a table that joins two"] += 1
    for sql in [f"INSERT OR IGNORE INTO {z3} (student_id, course_id) VALUES (7, 5)", f"INSERT OR IGNORE INTO {z3} (student_id, course_id) VALUES (7, 40)", f"INSERT OR IGNORE INTO {z3} (student_id, course_id) VALUES (7, 99)", f"INSERT INTO {z3} VALUES (7, 40, 2) ON CONFLICT (student_id, course_id) DO UPDATE SET grade = excluded.grade",
                f"INSERT INTO {z3} (student_id, course_id) VALUES (7, 40)", f"DELETE FROM {z3} WHERE student_id = 7 AND course_id = 40", f"DELETE FROM {z1} WHERE id IN (SELECT student_id FROM {z3} WHERE course_id = 5)", f"UPDATE {z2} SET id = id + 100 WHERE id IN (SELECT course_id FROM {z3} WHERE student_id = 8)", f"DELETE FROM {z2} WHERE id = 6"]:
        several(s, sql)
        state(s, z1, z2, z3)
    several(s, f"DROP TABLE {z1}")
    state(s, z3)
    several(s, f"DROP TABLE {z3}", f"DROP TABLE {z2}")

    # a chain of rows, up to the most that SQLite follows, and one more; with a last table whose key
    # does nothing or something
    for on, last in [("ON DELETE CASCADE", ""), ("ON DELETE CASCADE", "ON DELETE SET NULL"), ("ON DELETE CASCADE", "ON DELETE RESTRICT")]:
        several(s, f"CREATE TABLE {z1} (id INTEGER PRIMARY KEY, up INTEGER REFERENCES {z1} {on}) STRICT", f"CREATE TABLE {z2} (a INTEGER REFERENCES {z1} {last}) STRICT",
                f"WITH RECURSIVE k(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM k WHERE i < 1001) INSERT INTO {z1} SELECT i, nullif(i - 1, 0) FROM k")
        r = several(s, f"DELETE FROM {z1} WHERE id = 1")
        assert r["error"] == DEEP, r
        hard["a chain of 1,001 rows"] += 1
        several(s, f"SELECT count(*) FROM {z1}", f"DELETE FROM {z1} WHERE id = 500", f"SELECT count(*), max(id) FROM {z1}", f"DELETE FROM {z1}",
                f"WITH RECURSIVE k(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM k WHERE i < 1000) INSERT INTO {z1} SELECT i, nullif(i - 1, 0) FROM k")
        r = several(s, f"DELETE FROM {z1} WHERE id = 1")
        assert r["ok"] and r["all"] == 1000, r
        hard["a chain of 1,000 rows"] += 1
        several(s, f"SELECT count(*) FROM {z1}", f"DROP TABLE {z2}", f"DROP TABLE {z1}")
    several(s, f"CREATE TABLE {z1} (t INTEGER, n INTEGER, up INTEGER, PRIMARY KEY (t, n), FOREIGN KEY (t, up) REFERENCES {z1}(t, n) ON UPDATE CASCADE ON DELETE CASCADE) STRICT")
    for n in [1000, 1001]:
        several(s, f"WITH RECURSIVE k(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM k WHERE i < {n}) INSERT INTO {z1} SELECT 1, i, nullif(i - 1, 0) FROM k", f"UPDATE {z1} SET t = 2 WHERE n = 1", f"SELECT t, count(*) FROM {z1} GROUP BY t", f"DELETE FROM {z1}", f"SELECT count(*) FROM {z1}", f"DELETE FROM {z1} WHERE n % 2", f"DELETE FROM {z1} WHERE n > 500", f"DELETE FROM {z1}")
    several(s, f"DROP TABLE {z1}")


def main():
    os.makedirs(OUT, exist_ok=True)
    weights = [w for _, w in FORMS]
    corpus = []
    total = 0
    picked = [lambda s: each_action(s, "DELETE"), lambda s: each_action(s, "UPDATE"), shapes, alter]
    for i in range(SCHEMAS + len(picked)):
        s = Schema(i)
        if i >= SCHEMAS:
            picked[i - SCHEMAS](s)
        else:
            s.setup()
            for _ in range(PER):
                rng.choices(FORMS, weights)[0][0](s)
                s.state()
                f_fill(s)
            s.add(f"DELETE FROM {s.r}")
            hard["DROP TABLE refused"] += not s.add(f"DROP TABLE {rng.choice([s.p, s.c, s.s])}")["ok"]
            for name in [s.c, s.g, s.s, s.h, s.e]:
                s.add(f"SELECT rowid AS r, * FROM {name} ORDER BY rowid", ordered=True)
        total += len(s.results)
        tables = [s.p, s.c, s.g, s.s, s.h, s.e, s.r, s.z1, s.z2, s.z3]
        for r in s.results:
            r.pop("all", None)
            r.pop("skipped", None)
        corpus.append({"schema": i, "tables": tables, "results": s.results})
        write_luau(OUT, i, "fk_act_gen.py", tables, s.stmts)
    errors = write_json(OUT, corpus)
    none = [k for k, n in hard.items() if n == 0]
    if none:
        sys.exit("no statement came up for: " + ", ".join(none))
    print(f"{len(corpus)} schemas, {total} statements ({errors} errors in SQLite), SQLite {sqlite3.sqlite_version}")
    if "--count" in sys.argv:
        for k, n in hard.items():
            print(f"{n:6} {k}")


main()
