"""SQLite oracle for what table:onChange and SQL Trigger gates report: the rows each statement
changes, in order, with their old and new values. Covers INSERT of several rows, INSERT ...
SELECT, REPLACE, upserts, UPDATE, UPDATE ... FROM, and DELETE under each OR mode, on a parent, its
child, a table that points at itself, and one without an INTEGER PRIMARY KEY; the rows that
foreign key actions change; transactions and savepoints that are committed, released, and
undone; and DROP TABLE. Writes the same corpus format as gen.py, with a list of events for each
statement, and the tables to watch in each corpus_<i>.luau.

usage: python -I trig_gen.py <out dir> [schemas] [statements per schema] [seed]
       [--count]

SQLite's CREATE TRIGGER logs the changes into a table, which an undo empties with the rest. Its
AFTER triggers run once a row's foreign key actions are done, so their order isn't the order of
the changes; BEFORE triggers show where each change began, and in_order puts the two together.
A second connection, without triggers, gives the results, as a trigger leaves its mark on the
last row id of a statement that fails. SQLite runs no triggers for the rows that DROP TABLE's
actions change, where sql reports them: such a statement has no events to compare. With
triggers, SQLite fails an UPDATE OR REPLACE whose foreign key actions delete a row it has yet to
update, and without them it doesn't: a statement that goes another way with triggers than
without them is left out. For every statement the runner also plays the events on a copy of each
table, which must stay the same as the table.
"""
import os
import random
import sqlite3
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from corpus import lit, lua_str, result, tag, write_json, write_luau  # noqa: E402

OUT = sys.argv[1]
SCHEMAS = int(sys.argv[2]) if len(sys.argv) > 2 else 8
PER = int(sys.argv[3]) if len(sys.argv) > 3 else 200
SEED = int(sys.argv[4]) if len(sys.argv) > 4 else 1
rng = random.Random(SEED)

MODES = ["", "OR ABORT ", "OR FAIL ", "OR IGNORE ", "OR REPLACE ", "OR ROLLBACK "]
WIDTH = 4  # the most columns of a table

# how often each hard case came up
hard = {}
for verb in ["INSERT", "UPDATE", "upsert"]:
    for mode in MODES:
        hard[f"{verb} {mode}reports rows"] = 0
        hard[f"{verb} {mode}fails"] = 0
for name in [
    "INSERT ... SELECT", "UPDATE ... FROM", "DELETE of several rows", "REPLACE that deletes several rows for one", "UPDATE that replaces a row", "a row id that changes", "an upsert that adds and changes",
    "OR FAIL that keeps rows", "OR IGNORE that skips rows", "a row changed twice by one statement", "a row that comes and goes in one statement", "rows of another table by ON DELETE CASCADE",
    "rows of another table by ON DELETE SET NULL", "rows of another table by ON DELETE SET DEFAULT", "rows of another table by ON UPDATE", "actions through three tables", "a table that points at itself",
    "a replaced row with actions", "a COMMIT of several statements", "a ROLLBACK of changes", "a ROLLBACK TO that undoes some", "a RELEASE of the outermost savepoint", "a failure in a transaction that goes on",
    "OR ROLLBACK of a transaction with changes", "a statement that changes nothing", "a statement that goes another way with triggers",
    "a row that is updated after an action changed it",
    "DROP TABLE with actions",
]:
    hard[name] = 0


def in_order(log):
    """The changes of a statement as they happened, from its log: ("b" or "a", table, event, old
    id, new id, old values, new values) for each BEFORE and AFTER trigger. The ones between a
    change's two are what it started: the deletes of OR REPLACE, which come before the change
    itself, and the foreign key actions, which come after it. A BEFORE without an AFTER is a row
    that was skipped."""
    root = {"row": None, "kids": []}
    stack = [root]

    def close(node):
        """Hands what a skipped row started to the change around it."""
        stack[-1]["kids"].extend(node["kids"])

    for kind, *row in log:
        if kind == "b":
            stack.append({"row": row, "kids": []})
            continue
        while True:
            node = stack.pop()
            table, event, old = node["row"][:3]
            if (table, event) == (row[0], row[1]) and (event == "insert" or old == row[2]):
                break
            close(node)
        node["row"] = row
        stack[-1]["kids"].append(node)
    while len(stack) > 1:
        close(stack.pop())
    out = []

    def emit(node):
        event, kids = node["row"][1], node["kids"]
        first = len(kids) if event == "insert" else 0
        if event == "update":
            while first < len(kids) and kids[first]["row"][1] == "delete":
                first += 1
        for kid in kids[:first]:
            emit(kid)
        out.append(node["row"])
        for kid in kids[first:]:
            emit(kid)

    for node in root["kids"]:
        emit(node)
    return out


def as_left(changes):
    """The changes with each row's old values as the change before left them. SQLite reads a row
    it updates before OR REPLACE deletes another, so its old values miss what that delete's
    foreign key actions did to the row."""
    rows = {}
    for change in changes:
        table, _, old_id, new_id, old, new = change
        if old is not None:
            left = rows.pop((table, old_id), old)
            if left != old:
                hard["a row that is updated after an action changed it"] += 1
                change[4] = left
        if new is not None:
            rows[table, new_id] = new
    return changes


class Schema:
    """p (id, k, v), the parent; c (id, p, k, n), its child; g (id, c), whose rows point at c;
    s (id, up, v), which points at itself; r (name, v), without an INTEGER PRIMARY KEY; and
    d (id) with e (id, d), for DROP TABLE."""

    def __init__(self, i):
        self.i = i
        self.p, self.c, self.g, self.s, self.r, self.d, self.e = [f"{n}{i}" for n in "pcgsrde"]
        # plain has the same tables without the triggers, and gives each statement's result
        self.con, self.plain = [sqlite3.connect(":memory:", isolation_level=None) for _ in range(2)]
        for con in [self.con, self.plain]:
            con.execute("PRAGMA foreign_keys = ON")
        self.con.execute("PRAGMA recursive_triggers = ON")
        cells = ", ".join([f"o{j}" for j in range(WIDTH)] + [f"n{j}" for j in range(WIDTH)])
        self.con.execute(f"CREATE TABLE log (seq INTEGER PRIMARY KEY, kind, tab, event, oid, nid, {cells})")
        self.columns = {}
        self.stmts, self.results = [], []

    def make(self, name, columns, sql):
        """Creates a table and the triggers that log its changes."""
        assert self.add(sql)["ok"], self.results[-1]
        self.columns[name] = columns
        for kind, when in [("b", "BEFORE"), ("a", "AFTER")]:
            for event in ["insert", "update", "delete"]:
                old = "NULL" if event == "insert" else "old.rowid"
                new = "NULL" if event == "delete" else "new.rowid"
                into = [f"{side}{j}" for side in "on" for j in range(len(columns))]
                cells = [("NULL" if side == "old" and event == "insert" or side == "new" and event == "delete" else f"{side}.{c}") for side in ["old", "new"] for c in columns]
                self.con.execute(
                    f"CREATE TRIGGER {name}_{when}_{event} {when} {event.upper()} ON {name} FOR EACH ROW BEGIN "
                    f"INSERT INTO log (kind, tab, event, oid, nid, {', '.join(into)}) VALUES ('{kind}', '{name}', '{event}', {old}, {new}, {', '.join(cells)}); END"
                )

    def changed(self):
        """What the log holds, in order, once no transaction is open; and empties it."""
        rows = self.con.execute("SELECT * FROM log ORDER BY seq").fetchall()
        self.con.execute("DELETE FROM log")
        log = []
        for r in rows:
            n = len(self.columns[r[2]])
            log.append([r[1], r[2], r[3], r[4], r[5], [tag(v) for v in r[6:6 + n]] if r[3] != "insert" else None, [tag(v) for v in r[6 + WIDTH:6 + WIDTH + n]] if r[3] != "delete" else None])
        return as_left(in_order(log))

    def on_copy(self, sql, triggers):
        """What a statement would do, with or without the triggers that log the changes: its
        error or None, how many rows it changes, and every table's rows after it."""
        copy = sqlite3.connect(":memory:", isolation_level=None)
        copy.deserialize(self.con.serialize())
        copy.execute("PRAGMA foreign_keys = ON")
        copy.execute("PRAGMA recursive_triggers = ON")
        if not triggers:
            for (name,) in copy.execute("SELECT name FROM sqlite_master WHERE type = 'trigger'").fetchall():
                copy.execute(f"DROP TRIGGER {name}")
        why = None
        try:
            copy.execute(sql).fetchall()
        except sqlite3.Error as e:
            why = str(e)
        after = copy.execute("SELECT changes()").fetchone(), [copy.execute(f"SELECT rowid, * FROM {name} ORDER BY rowid").fetchall() for name in self.columns]
        copy.close()
        return why, None if why else after[0], after[1]

    def add(self, sql, params=None, events=True):
        verb = sql.split()[0]
        if verb in ("INSERT", "REPLACE", "UPDATE", "DELETE") and self.on_copy(sql, True) != self.on_copy(sql, False):
            hard["a statement that goes another way with triggers"] += 1
            sql, verb = "SELECT 1", "SELECT"
        logged = result(self.con, sql, params, True)
        r = result(self.plain, sql, params, True, verb not in ("CREATE", "ALTER", "DROP"))
        assert (r["ok"], r.get("error")) == (logged["ok"], logged.get("error")) and self.con.in_transaction == self.plain.in_transaction, (r, logged)
        if r["ok"]:
            r["changes"] = self.plain.execute("SELECT changes()").fetchone()[0] if verb in ("INSERT", "REPLACE", "UPDATE", "DELETE") else 0
        mine = [] if self.con.in_transaction else self.changed()
        # each table's changes, in order
        r["events"] = [e for name in self.columns for e in mine if e[0] == name] if events else None
        r["ordered_events"] = mine
        self.stmts.append((sql, params, True))
        self.results.append(r)
        return r

    def rows(self, name):
        return self.con.execute(f"SELECT count(*) FROM {name}").fetchone()[0]

    def setup(self):
        p, c, g, s, r = self.p, self.c, self.g, self.s, self.r

        def act(*some):
            return "".join(f" ON {event} {a}" for event in ["DELETE", "UPDATE"] for a in [rng.choice(some)])

        self.make(p, ["id", "k", "v"], f"CREATE TABLE {p} (id INTEGER PRIMARY KEY, k TEXT UNIQUE, v INTEGER NOT NULL DEFAULT 1 CHECK (v < 9)) STRICT")
        most = ["CASCADE", "CASCADE", "SET NULL", "SET DEFAULT"]
        # each of them once in four schemas
        gone = most[self.i % 4]
        self.make(c, ["id", "p", "k", "n"], f"CREATE TABLE {c} (id INTEGER PRIMARY KEY, p INTEGER DEFAULT 1 REFERENCES {p} ON DELETE {gone} ON UPDATE {pick(*most)}, k TEXT REFERENCES {p} (k){act(*most)}, n INTEGER UNIQUE) STRICT")
        self.make(g, ["id", "c"], f"CREATE TABLE {g} (id INTEGER PRIMARY KEY, c INTEGER REFERENCES {c}{act('CASCADE', 'CASCADE', 'SET NULL')}) STRICT")
        self.make(s, ["id", "up", "v"], f"CREATE TABLE {s} (id INTEGER PRIMARY KEY, up INTEGER REFERENCES {s} ON DELETE {['CASCADE', 'SET NULL'][self.i] if self.i < 2 else pick('CASCADE', 'SET NULL')} ON UPDATE {pick('CASCADE', 'CASCADE', 'SET NULL')}, v INTEGER UNIQUE) STRICT")
        self.make(r, ["name", "v"], f"CREATE TABLE {r} (name TEXT PRIMARY KEY, v REAL) STRICT")
        self.make(self.e, ["id", "d"], f"CREATE TABLE {self.e} (id INTEGER PRIMARY KEY, d INTEGER) STRICT")


def pick(*some):
    return rng.choice(some)


def mode_of():
    return rng.choice(MODES + ["", "OR REPLACE ", "OR FAIL ", "OR IGNORE "])


def values(rows):
    return ", ".join("(" + ", ".join(lit(v) for v in row) + ")" for row in rows)


def some(s, sql, others, right=0.8):
    have = [r[0] for r in s.con.execute(sql).fetchall()]
    return rng.choice(have) if have and rng.random() < right else rng.choice(others)


def where():
    # on no indexed column but the row id, so that both engines change the rows in the same order
    return pick(f"id = {rng.randint(1, 9)}", f"id = {rng.randint(1, 9)}", f"id > {rng.randint(3, 9)}", "id % 2 = 0", "id % 3 = 1", "1", "id > 90")


def row_for(s, name):
    if name == s.p:
        return [pick(None, rng.randint(1, 12)), pick(None, "a", "b", "c", "d", "e", "f", "g"), pick(1, 1, 2, 3, 9 if rng.random() < 0.3 else 4)]
    if name == s.c:
        return [pick(None, rng.randint(1, 12)), some(s, f"SELECT id FROM {s.p}", [None, 77, 88], 0.85), some(s, f"SELECT k FROM {s.p} WHERE k IS NOT NULL", [None], 0.8), pick(None, rng.randint(1, 15))]
    if name == s.g:
        return [pick(None, rng.randint(1, 9)), some(s, f"SELECT id FROM {s.c}", [None], 0.95)]
    if name == s.s:
        return [pick(None, rng.randint(1, 12)), some(s, f"SELECT id FROM {s.s}", [None], 0.8), pick(None, rng.randint(1, 15))]
    return [pick("a", "b", "c", "d", "e", "f", None), pick(None, 1.5, 2.0, 0.1)]


def tables(s):
    return rng.choice([s.p, s.p, s.c, s.c, s.g, s.s, s.s, s.r])


def cols(s, name):
    return ", ".join(s.columns[name])


def f_insert(s):
    name, mode = tables(s), mode_of()
    verb = "REPLACE" if mode == "OR REPLACE " and rng.random() < 0.3 else f"INSERT {mode}".rstrip()
    rows = [row_for(s, name) for _ in range(pick(1, 2, 3, 5))]
    return "INSERT", mode, s.add(f"{verb} INTO {name} ({cols(s, name)}) VALUES {values(rows)}{pick('', '', ' RETURNING *')}")


def f_select(s):
    mode = mode_of()
    body = pick(
        f"{s.p} (id, k, v) SELECT id + {pick(1, 2, 20)}, k || 'x', v FROM {s.p} WHERE id < 20 ORDER BY id",
        f"{s.c} (p, n) SELECT id, id + {rng.randint(0, 9)} FROM {s.p} ORDER BY id",
        f"{s.g} (c) SELECT id FROM {s.c} WHERE id % 2 = 1 ORDER BY id",
        f"{s.s} (id, up, v) SELECT id + {pick(1, 3)}, id, v FROM {s.s} WHERE id < 20 ORDER BY id",
        f"{s.r} (name, v) SELECT name || 'y', v FROM {s.r} WHERE length(name) < 3 ORDER BY rowid",
    )
    r = s.add(f"INSERT {mode}INTO {body}")
    if r["ordered_events"]:
        hard["INSERT ... SELECT"] += 1
    return "INSERT", mode, r


def f_upsert(s):
    mode = pick(*MODES)
    name, target, do = rng.choice([
        (s.p, "(k)", "v = v + 1"), (s.p, "(id)", "k = excluded.k"), (s.p, "(id)", "id = id + 20, v = excluded.v"), (s.s, "(id)", "v = excluded.v"), (s.s, "(v)", "up = excluded.up"), (s.r, "(name)", "v = excluded.v"),
        (s.c, "(n)", "k = excluded.k"),
    ])
    rows = [row_for(s, name) for _ in range(pick(1, 2, 4))]
    if rng.random() < 0.3:
        name, target, do = s.r, "(name)", pick("v = excluded.v", "v = coalesce(v, 0) + 1")
        rows = [[pick("a", "b", "c", "d", "e", "f"), pick(1.5, None)] for _ in rows]
    r = s.add(f"INSERT {mode}INTO {name} ({cols(s, name)}) VALUES {values(rows)} ON CONFLICT {target} DO UPDATE SET {do}")
    if {e[1] for e in r["ordered_events"] if e[0] == name} >= {"insert", "update"}:
        hard["an upsert that adds and changes"] += 1
    return "upsert", mode, r


def f_update(s):
    mode = mode_of()
    name = tables(s)
    sets = {
        s.p: ["v = v + 1", "k = k || 'z'", "k = 'a'", "id = id + 10", "id = id + 1", "id = 30 - id", "id = 5", "v = v", "k = NULL, v = 2", "v = v * 5"],
        s.c: ["n = n + 1", "n = 3", "p = NULL", "id = id + 10", "n = -n, k = NULL", "p = 99"],
        s.g: ["id = id + 5", "c = NULL"],
        s.s: ["v = v + 1", "v = 4", "id = id + 1", "id = id + 10", "up = id", "id = 40 - id", "up = NULL"],
        s.r: ["v = v * 2", "name = 'a'", "rowid = rowid + 10", "name = name || 'q'"],
    }[name]
    w = where().replace("id", "rowid") if name == s.r else where()
    return "UPDATE", mode, s.add(f"UPDATE {mode}{name} SET {rng.choice(sets)} WHERE {w}{pick('', '', ' RETURNING *')}")


def f_from(s):
    mode = mode_of()
    r = s.add(f"UPDATE {mode}{s.p} SET {pick('v = o.n % 9', 'id = o.id + 20')} FROM (SELECT id, max(n) AS n FROM {s.c} WHERE n IS NOT NULL GROUP BY id) AS o WHERE o.id = {s.p}.id")
    if r["ordered_events"]:
        hard["UPDATE ... FROM"] += 1
    return "UPDATE", mode, r


def f_delete(s):
    name = tables(s)
    w = where().replace("id", "rowid") if name == s.r else where()
    r = s.add(f"DELETE FROM {name} WHERE {w}")
    if sum(e[0] == name for e in r["ordered_events"]) > 1:
        hard["DELETE of several rows"] += 1
    return "DELETE", "", r


def f_drop(s):
    """A parent whose rows another table's point at, dropped."""
    if s.con.in_transaction:
        return None
    action = pick("CASCADE", "SET NULL")
    s.add(f"CREATE TABLE {s.d} (id INTEGER PRIMARY KEY, e INTEGER REFERENCES {s.e} ON DELETE CASCADE) STRICT")
    s.add(f"INSERT INTO {s.d} (id) VALUES (1), (2), (3)")
    # e gets its key now, as a table can't be watched before it is made
    if s.rows(s.e) == 0:
        s.add(f"INSERT INTO {s.e} VALUES (1, 1), (2, 2), (3, 2), (4, NULL)")
    s.add(f"ALTER TABLE {s.e} ADD COLUMN x{len(s.stmts)} INTEGER REFERENCES {s.d} ON DELETE {action}", events=False)
    column = f"x{len(s.stmts) - 1}"
    s.add(f"UPDATE {s.e} SET {column} = 1 + id % 3", events=False)
    r = s.add(f"DROP TABLE {s.d}", events=False)
    if r["ok"]:
        hard["DROP TABLE with actions"] += 1
        s.add(f"ALTER TABLE {s.e} DROP COLUMN {column}", events=False)
    return None


def note(s, verb, mode, r):
    """Counts the hard cases of a statement that ran outside a transaction, or failed in one."""
    ev = r["ordered_events"]
    if not r["ok"]:
        if verb != "DELETE":
            hard[f"{verb} {mode}fails"] += 1
        if ev:
            assert mode == "OR FAIL ", r
            hard["OR FAIL that keeps rows"] += 1
        if s.con.in_transaction:
            hard["a failure in a transaction that goes on"] += 1
        return
    if s.con.in_transaction:
        return
    if not ev:
        hard["a statement that changes nothing"] += 1
        return
    if verb != "DELETE":
        hard[f"{verb} {mode}reports rows"] += 1
    if verb == "INSERT" and mode == "OR IGNORE " and "VALUES" in r["sql"] and len(ev) < r["sql"].count("), (") + 1:
        hard["OR IGNORE that skips rows"] += 1
    run = most = 0
    for e in ev:
        run = run + 1 if e[1] == "delete" else 0
        most = max(most, run)
        if e[1] == "update" and e[2] != e[3]:
            hard["a row id that changes"] += 1
    target = ev[-1][0]
    mine = next(name for name in s.columns if f" {name} " in r["sql"] or f" {name}\n" in r["sql"])
    kinds = [e[1] for e in ev if e[0] == mine]
    if verb == "INSERT" and "delete" in kinds and most > 1:
        hard["REPLACE that deletes several rows for one"] += 1
    if verb == "UPDATE" and "delete" in kinds:
        hard["UPDATE that replaces a row"] += 1
    if verb in ("INSERT", "UPDATE") and "delete" in kinds and any(e[0] != mine for e in ev):
        hard["a replaced row with actions"] += 1
    seen = {}
    for e in ev:
        for i in {e[2], e[3]} - {None}:
            seen.setdefault((e[0], i), []).append(e[1])
    if any(v.count("update") > 1 for v in seen.values()):
        hard["a row changed twice by one statement"] += 1
    if any("insert" in v and "delete" in v[v.index("insert"):] for v in seen.values()):
        hard["a row that comes and goes in one statement"] += 1
    if mine == s.s and len(ev) > r["changes"] and "delete" not in kinds:
        hard["a table that points at itself"] += 1
    if len({e[0] for e in ev}) > 2:
        hard["actions through three tables"] += 1
    if verb == "DELETE" and mine == s.p:
        for e in ev:
            if e[0] == s.c and e[1] == "delete":
                hard["rows of another table by ON DELETE CASCADE"] += 1
            elif e[0] == s.c and e[4][1] != "i1" and e[5][1] == "i1":
                hard["rows of another table by ON DELETE SET DEFAULT"] += 1
            elif e[0] == s.c and "n" in e[5][1:3]:
                hard["rows of another table by ON DELETE SET NULL"] += 1
    if verb == "UPDATE" and mine == s.p and any(e[0] == s.c and e[1] == "update" for e in ev):
        hard["rows of another table by ON UPDATE"] += 1


def f_transaction(s):
    """A transaction of a few statements, with savepoints, that ends one way or another."""
    outer = pick("BEGIN", "BEGIN", "SAVEPOINT a")
    s.add(outer)
    logged = lambda: s.con.execute("SELECT count(*) FROM log").fetchone()[0]  # noqa: E731
    points = ["a"] if outer != "BEGIN" else []
    for _ in range(rng.randint(2, 8)):
        kind = rng.random()
        if kind < 0.25:
            points.append(pick("a", "b"))
            s.add(f"SAVEPOINT {points[-1]}")
        elif kind < 0.45 and points:
            had = logged()
            s.add(f"ROLLBACK TO {points[-1]}")
            if 0 < logged() < had:
                hard["a ROLLBACK TO that undoes some"] += 1
        elif kind < 0.52 and len(points) > 1:
            s.add(f"RELEASE {points.pop()}")
        else:
            had = logged()
            one = rng.choice([f_insert, f_select, f_upsert, f_update, f_update, f_from, f_delete])(s)
            note(s, *one)
            if not s.con.in_transaction:
                # OR ROLLBACK
                if had:
                    hard["OR ROLLBACK of a transaction with changes"] += 1
                return
    had = logged()
    if rng.random() < 0.3:
        s.add("ROLLBACK")
        hard["a ROLLBACK of changes"] += had > 0
    elif outer != "BEGIN" and points.count("a") == 1:
        r = s.add("RELEASE a")
        hard["a RELEASE of the outermost savepoint"] += len(r["ordered_events"]) > 0
    else:
        r = s.add("COMMIT")
        hard["a COMMIT of several statements"] += len(r["ordered_events"]) > 3


def f_fill(s):
    """Puts rows back, and takes some away when there are many."""
    for name, least in [(s.p, 5), (s.c, 5), (s.g, 4), (s.s, 6), (s.r, 3)]:
        n = s.rows(name)
        if n > 14:
            s.add(f"DELETE FROM {name} WHERE rowid % 3 > 0")
        elif n < least:
            if name == s.p:
                # the row that SET DEFAULT points at
                s.add(f"INSERT OR IGNORE INTO {name} (id) VALUES (1)")
            s.add(f"INSERT OR IGNORE INTO {name} ({cols(s, name)}) VALUES {values([row_for(s, name) for _ in range(6)])}")


def f_rare(s):
    """Statements that the others seldom give."""
    s.add(f"DELETE FROM {s.s}")
    s.add(f"INSERT INTO {s.s} VALUES (1, NULL, NULL), (4, NULL, 5), (10, 1, NULL)")
    s.add(f"UPDATE OR REPLACE {s.s} SET v = 4")
    s.add(f"INSERT OR REPLACE INTO {s.s} VALUES (71, NULL, NULL), (70, 71, NULL)")
    s.add(f"UPDATE OR REPLACE {s.s} SET id = id + 1 WHERE id = 70")
    s.add(f"INSERT OR IGNORE INTO {s.c} (id, p) VALUES (50, 1), (51, NULL)")
    s.add(f"INSERT OR IGNORE INTO {s.p} (id) VALUES (1), (40)")
    s.add(f"INSERT INTO {s.c} (id, p) VALUES (52, 40)")
    note(s, "DELETE", "", s.add(f"DELETE FROM {s.p} WHERE id = 40"))
    for mode in MODES:
        note(s, "INSERT", mode, s.add(f"INSERT {mode}INTO {s.c} (p) VALUES (NULL), (77)"))
        note(s, "UPDATE", mode, s.add(f"UPDATE {mode}{s.c} SET p = 99 WHERE id > 49"))
        if mode not in ("OR IGNORE ", "OR REPLACE "):
            note(s, "upsert", mode, s.add(f"INSERT {mode}INTO {s.s} VALUES (4, NULL, 5), (60, NULL, {60 + MODES.index(mode)}) ON CONFLICT (id) DO UPDATE SET v = v + 1"))


def main():
    os.makedirs(OUT, exist_ok=True)
    schemas = []
    for i in range(SCHEMAS):
        s = Schema(i)
        s.setup()
        f_fill(s)
        while len(s.stmts) < PER:
            f_fill(s)
            f = rng.choice([f_insert] * 4 + [f_select, f_upsert, f_upsert] + [f_update] * 5 + [f_from] + [f_delete] * 3 + [f_transaction] * 3 + [f_drop] * (len(s.stmts) % 5 == 0))
            one = f(s)
            if one:
                note(s, *one)
        f_rare(s)
        for r in s.results:
            del r["ordered_events"]
        watch = "\twatch = {\n" + "".join(f"\t\t{{ {', '.join(lua_str(x) for x in [name, *columns])} }},\n" for name, columns in s.columns.items()) + "\t},\n"
        write_luau(OUT, i, "trig_gen.py", [s.p, s.c, s.g, s.s, s.r, s.e, s.d], s.stmts, watch)
        schemas.append({"schema": i, "results": s.results})
    errors = write_json(OUT, schemas)
    total = sum(len(x["results"]) for x in schemas)
    none = [k for k, n in hard.items() if n == 0]
    if none:
        sys.exit("no statement came up for: " + ", ".join(none))
    changes = sum(len(r["events"] or ()) for x in schemas for r in x["results"])
    print(f"{SCHEMAS} schemas, {total} statements ({errors} errors in SQLite), {changes} changes, SQLite {sqlite3.sqlite_version}")
    if "--count" in sys.argv:
        for k, n in hard.items():
            print(f"{n:6} {k}")


main()
