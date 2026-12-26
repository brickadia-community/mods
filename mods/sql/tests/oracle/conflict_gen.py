"""SQLite oracle for rows that break several UNIQUE constraints at once: inserts, upserts with
and without a target, and updates under each OR mode, on tables whose constraints are on
columns, on the table (a PRIMARY KEY among them), and from CREATE UNIQUE INDEX, in any order.
Which constraint comes first decides the message, the row that DO UPDATE changes, and what is
left to the OR clause. Writes the same corpus format as gen.py.

usage: python -I conflict_gen.py <out dir> [schemas] [statements per schema] [seed]

The hard cases are counted from the constraints each new row breaks, and the generator fails
when one of them never came up.
"""
import os
import random
import sqlite3
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from corpus import lit, result, write_json, write_luau  # noqa: E402

OUT = sys.argv[1]
SCHEMAS = int(sys.argv[2]) if len(sys.argv) > 2 else 12
PER = int(sys.argv[3]) if len(sys.argv) > 3 else 150
SEED = int(sys.argv[4]) if len(sys.argv) > 4 else 1
rng = random.Random(SEED)

MODES = ["", "OR ABORT ", "OR FAIL ", "OR IGNORE ", "OR REPLACE ", "OR ROLLBACK "]
COLS = ["id", "k", "a", "b", "c", "d", "n"]
SETS = [
    "n = n + 1", "n = excluded.n", "a = excluded.a", "b = excluded.b, n = 0", "k = excluded.k", "k = k || 'x', a = a + 1", "c = excluded.c, d = excluded.d",
    "id = excluded.id", "id = id + 3", "a = NULL, b = NULL", "a = excluded.b, b = excluded.a", "n = NULL",
]
UPDATES = ["a = 2", "a = a + 1", "b = a", "a = b, b = a", "k = 'p'", "c = 1, d = 2", "d = c", "id = id + 1", "id = 3, a = 4, b = 5", "a = 1, b = 1, k = 'q'", "a = NULL", "n = NULL"]

hard = {}
for mode in MODES:
    for name in ["an insert that breaks two constraints", "an update that breaks a constraint", "an upsert on its target and another", "an upsert on others only", "an upsert with no target on two rows"]:
        hard[f"{mode}{name}"] = 0


class Schema:
    def __init__(self, i):
        self.i, self.t = i, f"t{i}"
        self.con = sqlite3.connect(":memory:", isolation_level=None)
        self.stmts = []
        self.results = []

    def add(self, sql, ordered=False):
        r = result(self.con, sql, None, ordered, not sql.startswith(("CREATE", "DROP")))
        self.stmts.append((sql, None, ordered))
        self.results.append(r)
        return r

    def setup(self):
        t, i = self.t, self.i
        key = ["none", "column", "table", "pair"][i % 4]
        cols = {
            "id": "id INTEGER" + (" PRIMARY KEY" if key == "none" else " UNIQUE" if i % 3 == 0 else ""),
            "k": "k TEXT" + (" PRIMARY KEY" if key == "column" else rng.choice(["", " UNIQUE"])),
            "a": "a INTEGER" + rng.choice(["", " UNIQUE"]),
            "b": "b INTEGER" + rng.choice(["", " UNIQUE"]),
            "c": "c INTEGER",
            "d": "d INTEGER",
            "n": "n INTEGER NOT NULL DEFAULT 0" + rng.choice(["", " CHECK (n < 9)"]),
        }
        tables = ["UNIQUE (c, d)"]
        if "UNIQUE" not in cols["a"]:
            tables.append("UNIQUE (a)")
        indexes = []
        if "UNIQUE" not in cols["b"]:
            rng.choice([tables, indexes]).append("UNIQUE (b)")
        if rng.random() < 0.5:
            indexes.append("UNIQUE (d, a)")
        if key == "table":
            tables.append("PRIMARY KEY (k)")
        elif key == "pair":
            tables.append("PRIMARY KEY (k, d)")
        rng.shuffle(tables)
        # the columns in any order, as each column's constraint goes by its place
        order = COLS[:]
        rng.shuffle(order)
        self.cols = order
        assert self.add(f"CREATE TABLE {t} ({', '.join([cols[c] for c in order] + tables)}) STRICT")["ok"]
        for j, ix in enumerate(indexes):
            assert self.add(f"CREATE UNIQUE INDEX {t}_{j} ON {t} {ix.removeprefix('UNIQUE ')}")["ok"]
        # every constraint's columns, as SQLite has them, the row id's among them
        self.keys = [["rowid"]] if key == "none" else []
        for row in self.con.execute(f"PRAGMA index_list({t})").fetchall():
            self.keys.append([r[2] for r in self.con.execute(f"PRAGMA index_info({row[1]})")])
        self.fill()

    def fill(self):
        for _ in range(12):
            self.add(f"INSERT OR IGNORE INTO {self.t} ({', '.join(COLS)}) VALUES {self.row()}")

    def values(self):
        small = [None, 1, 2, 3, 4, 5, 6, 7]
        return {
            "id": rng.choice(small), "k": rng.choice(["p", "q", "r", "s", "t", "u"]), "a": rng.choice(small), "b": rng.choice(small), "c": rng.choice(small[:5]),
            "d": rng.choice(small[:5]), "n": rng.choice([0, 1, 2, 3] * 4 + [None, 9]),
        }

    def row(self, v=None):
        v = v or self.values()
        return "(" + ", ".join(lit(v[c]) for c in COLS) + ")"

    def broken(self, v):
        """The row that v collides with, for each constraint that it breaks."""
        out = {}
        for key in self.keys:
            vals = [v["id" if c == "rowid" else c] for c in key]
            if None not in vals:
                hit = self.con.execute(f"SELECT rowid FROM {self.t} WHERE {' AND '.join(f'{c} = ?' for c in key)}", vals).fetchone()
                if hit:
                    out[", ".join(key).replace("rowid", "id")] = hit[0]
        return out

    def step(self):
        t = self.t
        mode = rng.choice(MODES)
        ret = rng.choice(["", "", "", " RETURNING *", " RETURNING id, n"])
        kind = rng.random()
        if self.con.execute(f"SELECT count(*) FROM {t}").fetchone()[0] < 4:
            self.fill()
        if kind < 0.25:
            where = rng.choice(["", " WHERE n < 2", f" WHERE n = {rng.randint(0, 3)}"])
            r = self.add(f"UPDATE {mode}{t} SET {rng.choice(UPDATES)}{where}{ret}")
            if (not r["ok"] and r["error"].startswith("UNIQUE")) or mode in ("OR IGNORE ", "OR REPLACE "):
                hard[f"{mode}an update that breaks a constraint"] += 1
            return
        first = self.values()
        rows = [first] + [self.values() for _ in range(rng.choice([0, 0, 1, 3]))]
        broken = self.broken(first)
        sql = f"INSERT {mode}INTO {t} ({', '.join(COLS)}) VALUES {', '.join(self.row(v) for v in rows)}"
        if kind < 0.4:
            if len(broken) > 1:
                hard[f"{mode}an insert that breaks two constraints"] += 1
            self.add(sql + ret)
            return
        target = rng.choice([None, *(", ".join(k).replace("rowid", "id") for k in self.keys)])
        if target is None:
            if len(set(broken.values())) > 1:
                hard[f"{mode}an upsert with no target on two rows"] += 1
        elif target in broken and len(broken) > 1:
            hard[f"{mode}an upsert on its target and another"] += 1
        elif broken and target not in broken:
            hard[f"{mode}an upsert on others only"] += 1
        do = "NOTHING" if rng.random() < 0.25 else f"UPDATE SET {rng.choice(SETS)}{rng.choice(['', '', ' WHERE excluded.n > 0'])}"
        self.add(f"{sql} ON CONFLICT {f'({target}) ' if target else ''}DO {do}{ret}")

    def check_state(self):
        self.add(f"SELECT rowid AS r, * FROM {self.t} ORDER BY rowid", ordered=True)


def main():
    os.makedirs(OUT, exist_ok=True)
    corpus = []
    total = 0
    for i in range(SCHEMAS):
        s = Schema(i)
        s.setup()
        for n in range(PER):
            s.step()
            if n % 5 == 4:
                s.check_state()
        total += len(s.results)
        corpus.append({"schema": i, "tables": [s.t], "results": s.results})
        write_luau(OUT, i, "conflict_gen.py", [s.t], s.stmts)
    errors = write_json(OUT, corpus)
    missing = [k for k, n in hard.items() if n == 0]
    if missing:
        sys.exit("never came up: " + "; ".join(missing))
    print(f"{SCHEMAS} schemas, {total} statements ({errors} errors in SQLite), SQLite {sqlite3.sqlite_version}")


main()
