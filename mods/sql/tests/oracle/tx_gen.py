"""SQLite oracle for sql's transaction statements and calls of several statements: BEGIN,
COMMIT, END, ROLLBACK, SAVEPOINT, RELEASE, and ROLLBACK TO, nested savepoints with names
that repeat, errors inside a transaction (what stays done), constraint failures under each
OR mode inside one (OR ROLLBACK ends it), AUTOINCREMENT marks that roll back, and calls of
several statements joined by semicolons, with semicolons inside strings, quoted names, and
comments. Writes the same corpus format as gen.py; a call of several statements also has
"parts", the result of each statement in order.

usage: python -I tx_gen.py <out dir> [schemas] [calls per schema] [seed]

Each call runs on SQLite as it is made: its statements one by one, in order, each with the
call's parameters, until the first that fails, which is the call's error. CREATE, DROP, and
ALTER run only before the first call, and calls of several statements take only named
parameters, so that every statement binds them the same way.
"""
import os
import random
import sqlite3
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from corpus import lit, tag, write_json, write_luau  # noqa: E402

OUT = sys.argv[1]
SCHEMAS = int(sys.argv[2]) if len(sys.argv) > 2 else 8
PER = int(sys.argv[3]) if len(sys.argv) > 3 else 55
SEED = int(sys.argv[4]) if len(sys.argv) > 4 else 1
rng = random.Random(SEED)


class Schema:
    """t (id, a INTEGER UNIQUE, b TEXT NOT NULL with a default, c REAL) and u (id
    AUTOINCREMENT, x INTEGER, y TEXT)."""

    def __init__(self, i):
        self.i = i
        self.t, self.u = f"t{i}", f"u{i}"
        self.con = sqlite3.connect(":memory:", isolation_level=None)
        self.stmts = []
        self.results = []

    def call(self, pieces, params=None, text=None, ordered=True):
        """Runs a call of the statements pieces (joined into text) and keeps it."""
        con = self.con
        sql = text if text is not None else "; ".join(pieces)
        r = {"sql": sql, "params": params, "ordered": ordered}
        parts = []
        error = None
        for piece in pieces:
            before = con.total_changes
            try:
                cur = con.execute(piece, params if params is not None else ())
                rows = cur.fetchall()
            except sqlite3.Error as e:
                error = str(e)
                break
            p = {"ok": True, "ordered": ordered and " RETURNING " not in piece}
            if cur.description:
                p["columns"] = [d[0] for d in cur.description]
                p["rows"] = [[tag(v) for v in row] for row in rows]
            p["changes"] = con.total_changes - before
            p["lastInsertId"] = con.execute("SELECT last_insert_rowid()").fetchone()[0]
            parts.append(p)
        if error is not None:
            r["ok"] = False
            r["error"] = error
        else:
            r.update(parts[-1])
            r["ordered"] = parts[-1]["ordered"]
            if len(pieces) > 1:
                r["parts"] = parts
        self.stmts.append((sql, params))
        self.results.append(r)
        return r

    def one(self, sql, params=None):
        return self.call([sql], params)

    def setup(self):
        t, u = self.t, self.u
        self.one(f"CREATE TABLE {t} (id INTEGER PRIMARY KEY, a INTEGER UNIQUE, b TEXT NOT NULL DEFAULT 'd', c REAL) STRICT")
        self.one(f"CREATE TABLE {u} (id INTEGER PRIMARY KEY AUTOINCREMENT, x INTEGER, y TEXT) STRICT")
        if self.i % 2 == 0:
            self.one(f"CREATE INDEX {u}_x ON {u} (x)")
        for a in rng.sample(range(10), rng.randint(3, 6)):
            self.one(f"INSERT INTO {t} (a, b, c) VALUES (?, ?, ?)", [a, rng.choice(TEXTS), rng.choice(REALS)])
        for _ in range(rng.randint(2, 4)):
            self.one(f"INSERT INTO {u} (x, y) VALUES (?, ?)", [rng.randint(0, 9), rng.choice(TEXTS)])

    def check(self):
        self.one(f"SELECT * FROM {self.t} ORDER BY id")
        self.one(f"SELECT * FROM {self.u} ORDER BY id")


TEXTS = ["x", "y;z", "it's", "", "a b", "--", "/*", ";"]
REALS = [None, 0.5, 1.0, 2.5]
# savepoint names: written as a name, quoted, as text, and in other letter cases
NAMES = ["a", "a", "b", "b", "c", "A", "B", "sp1", '"a"', "[b]", "'c'", "`sp1`", "'x;y'", "SP1", "left"]
OR_MODES = ["", "", "", " OR ABORT", " OR FAIL", " OR IGNORE", " OR REPLACE", " OR ROLLBACK", " OR ROLLBACK"]


def a_val():
    return rng.choice([None, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12])


def b_val():
    return rng.choice(TEXTS + [None])


def insert_t(s):
    mode = rng.choice(OR_MODES)
    rows = []
    for _ in range(rng.choice([1, 1, 2, 3])):
        a = a_val() if rng.random() < 0.95 else "'zz'"
        a = a if isinstance(a, str) else lit(a)
        if rng.random() < 0.2:
            rows.append(f"({rng.randint(1, 14)}, {a}, {lit(b_val())}, {lit(rng.choice(REALS))})")
        else:
            rows.append(f"(NULL, {a}, {lit(b_val())}, {lit(rng.choice(REALS))})")
    ret = " RETURNING id, a" if rng.random() < 0.15 else ""
    return f"INSERT{mode} INTO {s.t} (id, a, b, c) VALUES {', '.join(rows)}{ret}"


def update_t(s):
    mode = rng.choice(OR_MODES)
    sets = rng.choice(["a = a + 1", "a = a - 1", f"a = {rng.randint(0, 9)}", "b = NULL", "b = b || ';'", "c = coalesce(c, 0) + 1", "a = NULL", "id = id + 1"])
    where = rng.choice(["", f" WHERE id = {rng.randint(1, 12)}", f" WHERE a > {rng.randint(0, 8)}", " WHERE a IS NULL", f" WHERE id < {rng.randint(2, 9)}"])
    return f"UPDATE{mode} {s.t} SET {sets}{where}"


def delete_t(s):
    return rng.choice([
        f"DELETE FROM {s.t} WHERE id = {rng.randint(1, 12)}",
        f"DELETE FROM {s.t} WHERE a > {rng.randint(3, 10)}",
        f"DELETE FROM {s.t} WHERE b = ';'",
    ])


def insert_u(s):
    return rng.choice([
        f"INSERT INTO {s.u} (x, y) VALUES ({rng.randint(0, 9)}, {lit(rng.choice(TEXTS))})",
        f"INSERT INTO {s.u} (x, y) VALUES ({rng.randint(0, 9)}, 'p'), ({rng.randint(0, 9)}, 'q')",
        f"INSERT INTO {s.u} (id, x) VALUES ({rng.randint(1, 20)}, {rng.randint(0, 9)})",
        f"INSERT OR IGNORE INTO {s.u} (id, x) VALUES ({rng.randint(1, 8)}, 1)",
        f"INSERT INTO {s.u} (x, y) SELECT a, b FROM {s.t} WHERE a > {rng.randint(3, 9)} ORDER BY id",
        f"DELETE FROM {s.u} WHERE id = (SELECT max(id) FROM {s.u})",
        f"UPDATE {s.u} SET y = y || ';' WHERE x > {rng.randint(0, 9)}",
    ])


def select(s):
    return rng.choice([
        f"SELECT * FROM {s.t} ORDER BY id",
        f"SELECT count(*), total(a), max(id) FROM {s.t}",
        f"SELECT * FROM {s.u} ORDER BY id",
        f"SELECT max(id), count(*) FROM {s.u}",
        f"SELECT a AS \"a;b\", b AS [c;d] FROM {s.t} WHERE b LIKE '%;%' ORDER BY id",
        f"SELECT /* ; */ count(*) FROM {s.t} -- ;\n",
        f"SELECT 'x;y', ';' || b FROM {s.t} ORDER BY id LIMIT 2",
    ])


def name():
    return rng.choice(NAMES)


def tx_stmt(s):
    return rng.choice([
        "BEGIN", "BEGIN", "BEGIN TRANSACTION", "BEGIN DEFERRED", "BEGIN IMMEDIATE",
        "BEGIN EXCLUSIVE TRANSACTION", "BEGIN TRANSACTION tx",
        "COMMIT", "COMMIT", "END", "END TRANSACTION", "COMMIT TRANSACTION tx",
        "ROLLBACK", "ROLLBACK TRANSACTION",
        f"SAVEPOINT {name()}", f"SAVEPOINT {name()}", f"SAVEPOINT {name()}", f"SAVEPOINT {name()}",
        f"RELEASE {name()}", f"RELEASE SAVEPOINT {name()}", f"RELEASE {name()}",
        f"ROLLBACK TO {name()}", f"ROLLBACK TO SAVEPOINT {name()}",
        f"ROLLBACK TRANSACTION TO {name()}", f"ROLLBACK TRANSACTION tx TO SAVEPOINT {name()}",
    ])


def change(s):
    return rng.choice([insert_t, insert_t, insert_t, update_t, update_t, delete_t, insert_u, insert_u])(s)


def stmt(s):
    return rng.choices([tx_stmt, change, select], [4, 5, 1])[0](s)


SEPS = [";", "; ", ";\n", " ;  ", ";;", "; -- a; b\n", "; /* c;d */ ", ";\n\t", "; ; "]


def multi(s):
    """A call of several statements, joined by semicolons and comments."""
    n = rng.choice([2, 2, 3, 3, 4, 5])
    pieces = [stmt(s) for _ in range(n)]
    if rng.random() < 0.3:
        pieces = ["BEGIN"] + pieces[:-1] + [rng.choice(["COMMIT", "ROLLBACK", "END", "SELECT 1"])]
    params = None
    if rng.random() < 0.2:
        params = {"v": rng.randint(0, 12), "w": rng.choice(TEXTS)}
        pieces[rng.randrange(n)] = f"INSERT INTO {s.t} (a, b) VALUES (:v, :w)"
    text = pieces[0]
    for p in pieces[1:]:
        text += rng.choice(SEPS) + p
    if rng.random() < 0.3:
        text += rng.choice([";", "; ", ";;", "; -- end"])
    if rng.random() < 0.1:
        text = rng.choice(["; ", "\n", "/* x */ ", "-- start\n"]) + text
    return s.call(pieces, params, text)


def fixed(s):
    """Hand-picked sequences: the edge cases of each rule."""
    t, u = s.t, s.u
    seqs = [
        ["BEGIN", "BEGIN", "SAVEPOINT a", "BEGIN", "COMMIT", "COMMIT", "ROLLBACK", "END"],
        # SAVEPOINT outside a transaction opens one; RELEASE of it commits
        ["SAVEPOINT a", f"INSERT INTO {t} (a, b) VALUES (20, 'sp')", "RELEASE a", "ROLLBACK"],
        # the inner of two savepoints of the same name goes first
        ["SAVEPOINT a", f"INSERT INTO {t} (a) VALUES (21)", "SAVEPOINT A", f"INSERT INTO {t} (a) VALUES (22)",
         "RELEASE a", f"SELECT a FROM {t} WHERE a > 20 ORDER BY a", "ROLLBACK TO a", f"SELECT a FROM {t} WHERE a > 20 ORDER BY a",
         "RELEASE SAVEPOINT a", "ROLLBACK"],
        # ROLLBACK TO the outermost savepoint keeps the transaction open
        ["SAVEPOINT x", f"INSERT INTO {t} (a) VALUES (23)", "ROLLBACK TO x", f"INSERT INTO {t} (a) VALUES (24)",
         "ROLLBACK TO SAVEPOINT x", "COMMIT", f"SELECT a FROM {t} WHERE a > 20"],
        ["ROLLBACK TO nope", "RELEASE nope", "BEGIN", "RELEASE nope", "ROLLBACK TO nope", "COMMIT"],
        # five levels, undone from the middle
        ["BEGIN"] + [f"SAVEPOINT s{k}; INSERT INTO {u} (x, y) VALUES ({k}, 'lvl')" for k in range(5)]
        + ["ROLLBACK TO s2", f"SELECT x FROM {u} WHERE y = 'lvl' ORDER BY id", "RELEASE s1",
           f"SELECT x FROM {u} WHERE y = 'lvl' ORDER BY id", "ROLLBACK TO s0", "COMMIT", f"SELECT count(*) FROM {u} WHERE y = 'lvl'"],
        # OR ROLLBACK: a broken constraint ends the transaction; a type error doesn't
        ["BEGIN", f"INSERT INTO {t} (a) VALUES (30)", f"INSERT OR ROLLBACK INTO {t} (a) VALUES ('zz')",
         f"SELECT a FROM {t} WHERE a = 30", f"INSERT OR ROLLBACK INTO {t} (a) VALUES (30)",
         f"SELECT a FROM {t} WHERE a = 30", "COMMIT"],
        ["BEGIN", f"INSERT INTO {t} (a) VALUES (31)", "SAVEPOINT q", f"UPDATE OR ROLLBACK {t} SET b = NULL WHERE a = 31",
         "ROLLBACK", f"SELECT a FROM {t} WHERE a = 31"],
        [f"INSERT OR ROLLBACK INTO {t} (a) VALUES (32), (32)", f"SELECT a FROM {t} WHERE a = 32", "ROLLBACK"],
        # OR FAIL keeps the rows before the broken one, in the transaction
        ["BEGIN", f"INSERT OR FAIL INTO {t} (a) VALUES (33), (34), (33), (35)", f"SELECT a FROM {t} WHERE a > 32 ORDER BY a",
         "SAVEPOINT f", f"UPDATE OR FAIL {t} SET a = 34 WHERE a = 33", "ROLLBACK TO f", f"SELECT a FROM {t} WHERE a > 32 ORDER BY a", "COMMIT"],
        ["BEGIN", f"INSERT OR IGNORE INTO {t} (a) VALUES (33), (36)", f"INSERT OR REPLACE INTO {t} (id, a, b) VALUES (1, 36, 'r')",
         f"INSERT INTO {t} (a, b) VALUES (36, 'up') ON CONFLICT (a) DO UPDATE SET b = excluded.b",
         f"SELECT id, a, b FROM {t} WHERE a >= 33 ORDER BY a", "ROLLBACK", f"SELECT id, a, b FROM {t} WHERE a >= 33 ORDER BY a"],
        # AUTOINCREMENT marks go back with ROLLBACK and ROLLBACK TO
        [f"SELECT max(id) FROM {u}", "BEGIN", f"INSERT INTO {u} (x) VALUES (100)", f"INSERT INTO {u} (id, x) VALUES (500, 101)",
         "ROLLBACK", f"INSERT INTO {u} (x) VALUES (102) RETURNING id",
         "SAVEPOINT m", f"INSERT INTO {u} (id, x) VALUES (900, 103)", "ROLLBACK TO m", "RELEASE m",
         f"INSERT INTO {u} (x) VALUES (104) RETURNING id"],
        # what a failing statement leaves inside a transaction
        ["BEGIN", f"INSERT INTO {t} (a) VALUES (40)", f"INSERT INTO {t} (a) VALUES (41), (40)", f"UPDATE {t} SET a = 'no' WHERE a = 40",
         f"SELECT a FROM {t} WHERE a >= 40 ORDER BY a", "COMMIT", f"SELECT a FROM {t} WHERE a >= 40 ORDER BY a"],
        ["SAVEPOINT \"\"", "RELEASE \"\"", "SAVEPOINT 'x;y'", "RELEASE 'X;Y'", "SAVEPOINT left", "ROLLBACK TO LEFT", "END TRANSACTION"],
        ["BEGIN TRANSACTION foo", "COMMIT TRANSACTION bar", "BEGIN IMMEDIATE", "SAVEPOINT a", "ROLLBACK TRANSACTION foo TO a", "ROLLBACK TRANSACTION"],
    ]
    for seq in seqs:
        for sql in seq:
            if "; " in sql:
                s.call(sql.split("; "))
            else:
                s.one(sql)
    s.check()
    # calls of several statements
    calls = [
        ["BEGIN", f"INSERT INTO {t} (a, b) VALUES (50, 'm;1')", f"INSERT INTO {t} (a, b) VALUES (51, 'm;2')", "COMMIT"],
        ["BEGIN", f"INSERT INTO {t} (a) VALUES (52)", f"INSERT INTO {t} (a) VALUES (52)", "COMMIT"],
        [f"INSERT INTO {t} (a) VALUES (53)", "COMMIT"],
        ["ROLLBACK"],
        [f"SELECT a FROM {t} WHERE a >= 50 ORDER BY a", f"SELECT count(*) FROM {t}"],
        [f"INSERT INTO {t} (a) VALUES (54)", "SELEC 1", f"INSERT INTO {t} (a) VALUES (55)"],
        [f"INSERT INTO {t} (a) VALUES (56)", "SELECT 'unfinished"],
        ["SAVEPOINT a", f"INSERT INTO {t} (a) VALUES (57) RETURNING a, b", "ROLLBACK TO a", f"SELECT count(*) FROM {t} WHERE a = 57", "RELEASE a"],
        [f"SELECT a FROM {t} WHERE a >= 50 ORDER BY a"],
    ]
    texts = [
        None,
        None,
        None,
        None,
        f"SELECT a FROM {t} WHERE a >= 50 ORDER BY a;;  ; SELECT count(*) FROM {t};",
        None,
        None,
        None,
        f"-- a; comment\nSELECT a /* ; */ FROM {t} WHERE a >= 50 ORDER BY a -- ;",
    ]
    for pieces, text in zip(calls, texts):
        s.call(pieces, None, text)
    s.call(["BEGIN", f"INSERT INTO {t} (a, b) VALUES (:v, :w)", f"UPDATE {t} SET b = :w || b WHERE a = :v", "COMMIT"], {"v": 60, "w": "n;"})
    s.call([f"SELECT a AS \"x;\"\"y\", b AS `p;q` FROM {t} WHERE a = 60", f"SELECT [a;b] FROM (SELECT 1 AS [a;b])"])
    s.check()


def main():
    os.makedirs(OUT, exist_ok=True)
    corpus = []
    total = 0
    for i in range(SCHEMAS + 1):
        s = Schema(i)
        s.setup()
        if i == SCHEMAS:
            fixed(s)
        else:
            for n in range(PER):
                if rng.random() < 0.3:
                    multi(s)
                else:
                    sql = stmt(s)
                    s.one(sql)
                if n % 10 == 9:
                    s.check()
        # every schema ends with no transaction open
        s.one("ROLLBACK")
        s.check()
        res = s.results
        total += len(res)
        corpus.append({"schema": i, "tables": [s.t, s.u], "results": res})
        write_luau(OUT, i, "tx_gen.py", [s.t, s.u], s.stmts)
    errors = write_json(OUT, corpus)
    multis = sum(1 for s in corpus for r in s["results"] if "parts" in r)
    print(f"{SCHEMAS + 1} schemas, {total} calls ({multis} of several statements, {errors} errors in SQLite), SQLite {sqlite3.sqlite_version}")


main()
