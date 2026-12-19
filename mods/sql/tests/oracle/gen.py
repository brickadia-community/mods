"""SQLite oracle for sql: writes a corpus of statements and SQLite's answers.

usage: python -I gen.py <out dir> [schemas] [statements per schema] [seed]

Writes <out dir>/corpus.json (every statement with SQLite's result) and one Luau data
module per schema, <out dir>/corpus_<n>.luau, that the in-game runners embed. Each schema
runs in a fresh in-memory SQLite database with STRICT tables.

A result is {ok, columns, rows, changes, lastInsertId, ordered}. Values are tagged
strings: "i<integer>", "r<real as %.17g>", "s<text>", "n" for NULL.
"""
import os
import random
import sqlite3
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from corpus import q, run, write_json, write_luau  # noqa: E402

assert sqlite3.sqlite_version_info >= (3, 37, 0), "STRICT tables need SQLite 3.37"

OUT = sys.argv[1]
SCHEMAS = int(sys.argv[2]) if len(sys.argv) > 2 else 20
PER = int(sys.argv[3]) if len(sys.argv) > 3 else 100
SEED = int(sys.argv[4]) if len(sys.argv) > 4 else 1
rng = random.Random(SEED)

WORDS = ["alpha", "Beta", "gamma", "delta", "Echo", "fox", "golf", "hotel", "india", "Juliet",
         "kilo", "lima", "mike", "north", "oscar", "papa", "red", "blue", "green", "gray",
         "a b", "x,y", "50%", "under_score", "it's", "café", "naïve", "", "  pad  ", "ZULU"]
TEAMS = ["red", "blue", "green", "gold"]


def lit(kind, v):
    if v is None:
        return "NULL"
    if kind == "TEXT":
        return q(v)
    if kind == "REAL":
        return repr(float(v))
    return str(v)


def rand_value(kind, nullable=True):
    if nullable and rng.random() < 0.12:
        return None
    if kind == "INTEGER":
        return rng.choice([rng.randint(-20, 120), rng.randint(0, 10), rng.randint(-1000, 1000)])
    if kind == "REAL":
        return rng.randint(-400, 400) / 4
    return rng.choice(WORDS)


# --- schemas -----------------------------------------------------------------------------

class Col:
    def __init__(self, name, kind, pk=False, notnull=False, unique=False, default=None):
        self.name, self.kind, self.pk, self.notnull, self.unique, self.default = name, kind, pk, notnull, unique, default

    def ddl(self):
        s = f"{self.name} {self.kind}"
        if self.pk:
            s += " PRIMARY KEY"
        if self.notnull:
            s += " NOT NULL"
        if self.unique:
            s += " UNIQUE"
        if self.default is not None:
            s += " DEFAULT " + lit(self.kind, self.default)
        return s


class Table:
    def __init__(self, name, cols, extra=None):
        self.name, self.cols, self.extra = name, cols, extra or []
        self.has_pk = any(c.pk for c in cols)

    def ddl(self, if_not_exists=False):
        parts = [c.ddl() for c in self.cols] + self.extra
        ine = "IF NOT EXISTS " if if_not_exists else ""
        return f"CREATE TABLE {ine}{self.name} ({', '.join(parts)}) STRICT"

    def key(self):
        return "id" if self.has_pk else "rowid"

    def of(self, kind):
        return [c for c in self.cols if c.kind == kind and not c.pk]


def make_schema(i):
    """A list of tables, varied by index."""
    r = random.Random(SEED * 1000 + i)
    name = ["scores", "players", "items", "events", "notes"][i % 5] + str(i)
    cols = [Col("id", "INTEGER", pk=True)] if i % 4 != 3 else []
    cols.append(Col("name", "TEXT", notnull=(i % 3 == 0), unique=(i % 2 == 0)))
    cols.append(Col("points", "INTEGER", default=0 if i % 3 == 1 else None))
    cols.append(Col("best", "REAL"))
    cols.append(Col("team", "TEXT", default="red" if i % 5 == 2 else None))
    if i % 2 == 1:
        cols.append(Col("level", "INTEGER", notnull=True, default=1))
    if i % 6 == 5:
        cols.append(Col("score", "REAL", default=1.5))
    extra = ["UNIQUE (team, points)"] if i % 7 == 4 else []
    tables = [Table(name, cols, extra)]
    if i % 3 != 2:
        tables.append(Table("teams" + str(i), [Col("id", "INTEGER", pk=True), Col("tname", "TEXT", unique=True, notnull=True),
                                               Col("color", "TEXT"), Col("bonus", "INTEGER", default=5)]))
    if i % 5 == 4:
        tables.append(Table("log" + str(i), [Col("seq", "INTEGER"), Col("msg", "TEXT"), Col("weight", "REAL")]))
    return tables


# --- expressions -------------------------------------------------------------------------

class Ctx:
    def __init__(self, tables, alias=None):
        self.tables = tables      # [(table, prefix or None)]

    def cols(self, kind):
        out = []
        for t, p in self.tables:
            for c in t.cols:
                if c.kind == kind:
                    out.append((p + "." if p else "") + c.name)
        return out


def gen(ctx, kind, depth=0):
    """An expression of SQL type kind: INTEGER, REAL, TEXT or BOOL (0/1 integer)."""
    leaf = depth >= 2 or rng.random() < 0.35
    if kind == "BOOL":
        return gen_bool(ctx, depth)
    cols = ctx.cols(kind)
    if leaf:
        if cols and rng.random() < 0.7:
            return rng.choice(cols)
        return lit(kind, rand_value(kind, nullable=rng.random() < 0.1))
    d = depth + 1
    if kind == "INTEGER":
        pick = rng.randrange(12)
        if pick == 0: return f"{gen(ctx, 'INTEGER', d)} + {gen(ctx, 'INTEGER', d)}"
        if pick == 1: return f"{gen(ctx, 'INTEGER', d)} - {gen(ctx, 'INTEGER', d)}"
        if pick == 2: return f"({gen(ctx, 'INTEGER', d)}) * {rng.randint(-3, 5)}"
        if pick == 3: return f"{gen(ctx, 'INTEGER', d)} / {rng.choice([1, 2, 3, -2, 7, 0])}"
        if pick == 4: return f"{gen(ctx, 'INTEGER', d)} % {rng.choice([2, 3, -3, 5, 0])}"
        if pick == 5: return f"abs({gen(ctx, 'INTEGER', d)})"
        if pick == 6: return f"length({gen(ctx, 'TEXT', d)})"
        if pick == 7: return f"CASE WHEN {gen_bool(ctx, d)} THEN {gen(ctx, 'INTEGER', d)} ELSE {gen(ctx, 'INTEGER', d)} END"
        if pick == 8: return f"coalesce({gen(ctx, 'INTEGER', d)}, {rng.randint(-5, 5)})"
        if pick == 9: return f"instr({gen(ctx, 'TEXT', d)}, {q(rng.choice(['a', 'e', 'o', ' ', 'ta']))})"
        if pick == 10: return f"{rng.choice(['max', 'min'])}({gen(ctx, 'INTEGER', d)}, {gen(ctx, 'INTEGER', d)})"
        return f"-{gen(ctx, 'INTEGER', d)}" if rng.random() < 0.5 else f"CAST({gen(ctx, 'REAL', d)} AS INTEGER)"
    if kind == "REAL":
        pick = rng.randrange(8)
        if pick == 0: return f"{gen(ctx, 'REAL', d)} + {gen(ctx, rng.choice(['REAL', 'INTEGER']), d)}"
        if pick == 1: return f"{gen(ctx, 'REAL', d)} * {rng.choice(['2', '0.5', '-1.25', '4.0'])}"
        if pick == 2: return f"round({gen(ctx, 'REAL', d)})"
        if pick == 3: return f"abs({gen(ctx, 'REAL', d)})"
        if pick == 4: return f"{gen(ctx, 'REAL', d)} - {gen(ctx, 'INTEGER', d)}"
        if pick == 5: return f"coalesce({gen(ctx, 'REAL', d)}, 0.5)"
        if pick == 6: return f"{gen(ctx, 'INTEGER', d)} / 4.0"
        return f"CASE WHEN {gen_bool(ctx, d)} THEN {gen(ctx, 'REAL', d)} ELSE 1.0 END"
    # TEXT
    pick = rng.randrange(10)
    if pick == 0: return f"upper({gen(ctx, 'TEXT', d)})"
    if pick == 1: return f"lower({gen(ctx, 'TEXT', d)})"
    if pick == 2: return f"{gen(ctx, 'TEXT', d)} || {gen(ctx, rng.choice(['TEXT', 'INTEGER']), d)}"
    if pick == 3: return f"substr({gen(ctx, 'TEXT', d)}, {rng.randint(-4, 5)}, {rng.randint(0, 4)})"
    if pick == 4: return f"substr({gen(ctx, 'TEXT', d)}, {rng.randint(-3, 4)})"
    if pick == 5: return f"trim({gen(ctx, 'TEXT', d)})"
    if pick == 6: return f"replace({gen(ctx, 'TEXT', d)}, {q(rng.choice(['a', 'e', ' ', '']))}, {q(rng.choice(['-', 'XY', '']))})"
    if pick == 7: return f"coalesce({gen(ctx, 'TEXT', d)}, 'none')"
    if pick == 8: return f"CASE {gen(ctx, 'INTEGER', d)} WHEN 0 THEN 'zero' WHEN 1 THEN 'one' ELSE 'many' END"
    return f"{rng.choice(['ltrim', 'rtrim'])}({gen(ctx, 'TEXT', d)})"


def gen_bool(ctx, depth=0):
    d = depth + 1
    pick = rng.randrange(13 if depth < 2 else 9)
    if pick <= 2:
        k = rng.choice(["INTEGER", "INTEGER", "REAL", "TEXT"])
        op = rng.choice(["=", "<>", "<", "<=", ">", ">=", "!=", "=="])
        return f"{gen(ctx, k, d)} {op} {gen(ctx, k, d)}"
    if pick == 3:
        k = rng.choice(["INTEGER", "TEXT", "REAL"])
        return f"{gen(ctx, k, d)} IS {rng.choice(['', 'NOT '])}NULL"
    if pick == 4:
        vals = ", ".join(lit("INTEGER", rand_value("INTEGER", False)) for _ in range(rng.randint(1, 4)))
        return f"{gen(ctx, 'INTEGER', d)} {rng.choice(['', 'NOT '])}IN ({vals})"
    if pick == 5:
        a, b = sorted([rng.randint(-20, 100), rng.randint(-20, 100)])
        return f"{gen(ctx, 'INTEGER', d)} {rng.choice(['', 'NOT '])}BETWEEN {a} AND {b}"
    if pick == 6:
        pat = rng.choice(["%a%", "a%", "%o", "_e%", "%", "B%", "%\\_%", "%a_", "____", "%50%%"])
        return f"{gen(ctx, 'TEXT', d)} {rng.choice(['', 'NOT '])}LIKE {q(pat)}"
    if pick == 7:
        vals = ", ".join(q(rng.choice(WORDS)) for _ in range(rng.randint(1, 3)))
        return f"{gen(ctx, 'TEXT', d)} IN ({vals})"
    if pick == 8:
        k = rng.choice(["INTEGER", "TEXT"])
        return f"{gen(ctx, k, d)} IS {rng.choice(['', 'NOT '])}{gen(ctx, k, d)}"
    if pick == 9:
        return f"{gen_bool(ctx, d)} AND {gen_bool(ctx, d)}"
    if pick == 10:
        return f"{gen_bool(ctx, d)} OR {gen_bool(ctx, d)}"
    if pick == 11:
        return f"NOT ({gen_bool(ctx, d)})"
    return f"({gen_bool(ctx, d)})"


# --- statements ---------------------------------------------------------------------------

class Builder:
    def __init__(self, tables):
        self.tables = tables
        self.live = []     # created tables
        self.stmts = []    # (sql, params, ordered)

    def add(self, sql, params=None, ordered=True):
        self.stmts.append((sql, params, ordered))

    def row_values(self, t, cols):
        out = []
        for c in cols:
            v = rand_value(c.kind, nullable=not c.notnull)
            if c.unique and c.kind == "TEXT" and v is not None and rng.random() < 0.85:
                v = v + str(rng.randint(0, 400))
            out.append(v)
        return out

    def insert(self, t, style=None):
        cols = [c for c in t.cols if not c.pk or rng.random() < 0.15]
        if rng.random() < 0.3:
            cols = [c for c in cols if c.notnull or rng.random() < 0.7]
        n = rng.choice([1, 1, 1, 2, 3, 5])
        rows = [self.row_values(t, cols) for _ in range(n)]
        for row in rows:
            for k, c in enumerate(cols):
                if c.pk and row[k] is not None:
                    row[k] = rng.randint(1, 200)
        style = style or rng.choice(["lit", "lit", "pos", "named"])
        names = ", ".join(c.name for c in cols)
        if style == "lit":
            vals = ", ".join("(" + ", ".join(lit(c.kind, v) for c, v in zip(cols, row)) + ")" for row in rows)
            self.add(f"INSERT INTO {t.name} ({names}) VALUES {vals}")
        elif style == "pos":
            vals = ", ".join("(" + ", ".join("?" for _ in cols) + ")" for _ in rows)
            flat = [v for row in rows for v in row]
            if rng.random() < 0.3:
                # numbers sent as text, as gate parameters arrive: STRICT columns convert them
                flat = [str(v) if isinstance(v, (int, float)) and not isinstance(v, bool) else v for v in flat]
            self.add(f"INSERT INTO {t.name} ({names}) VALUES {vals}", flat)
        else:
            row = rows[0]
            vals = "(" + ", ".join(":" + c.name for c in cols) + ")"
            self.add(f"INSERT INTO {t.name} ({names}) VALUES {vals}", {c.name: v for c, v in zip(cols, row)})

    def bad_insert(self, t):
        cols = [c for c in t.cols if not c.pk]
        c = rng.choice(cols)
        row = self.row_values(t, cols)
        k = cols.index(c)
        if c.kind == "TEXT":
            row[k] = rng.choice([12, 3.5])  # strict: a number into TEXT fails in both? (SQLite converts) -> use a blob-free case
            row[k] = None if c.notnull else row[k]
            if row[k] is not None:
                return self.insert(t)
        elif c.kind == "INTEGER":
            row[k] = rng.choice(["abc", 2.5])
        else:
            row[k] = "x1"
        names = ", ".join(x.name for x in cols)
        self.add(f"INSERT INTO {t.name} ({names}) VALUES (" + ", ".join(lit(x.kind, v) if not (x is c) else (q(v) if isinstance(v, str) else repr(v) if v is not None else "NULL") for x, v in zip(cols, row)) + ")")

    def select(self, t, joined=None):
        if joined and rng.random() < 0.5:
            return self.join_select(t, joined)
        ctx = Ctx([(t, None)])
        pick = rng.randrange(10)
        where = f" WHERE {gen_bool(ctx)}" if rng.random() < 0.75 else ""
        if pick <= 3:
            exprs = [gen(ctx, rng.choice(["INTEGER", "REAL", "TEXT", "BOOL"])) for _ in range(rng.randint(1, 4))]
            alias = rng.random() < 0.3
            sel = ", ".join(e + (f" AS c{k}" if alias else "") for k, e in enumerate(exprs))
            order, lim = self.order(t)
            self.add(f"SELECT {t.key()}, {sel} FROM {t.name}{where}{order}{lim}", ordered=bool(order))
        elif pick == 4:
            order, lim = self.order(t)
            self.add(f"SELECT * FROM {t.name}{where}{order}{lim}", ordered=bool(order))
        elif pick == 5:
            agg = self.aggs(ctx)
            self.add(f"SELECT {agg} FROM {t.name}{where}")
        elif pick in (6, 7):
            g = rng.choice([c.name for c in t.cols if c.kind in ("TEXT", "INTEGER") and not c.pk] or ["rowid"])
            agg = self.aggs(ctx)
            having = f" HAVING COUNT(*) > {rng.randint(0, 2)}" if rng.random() < 0.4 else ""
            self.add(f"SELECT {g}, {agg} FROM {t.name}{where} GROUP BY {g}{having} ORDER BY {g}")
        elif pick == 8 and rng.random() < 0.5:
            c = rng.choice([c for c in t.cols if c.kind != "TEXT"])
            v = rand_value(c.kind, nullable=False)
            op = rng.choice(["=", "<", ">=", "!="])
            self.add(f"SELECT * FROM {t.name} WHERE {c.name} {op} ? ORDER BY {t.key()}", [str(v)])
        elif pick == 8:
            c = rng.choice([c.name for c in t.cols if not c.pk])
            self.add(f"SELECT DISTINCT {c} FROM {t.name}{where} ORDER BY {c}")
        else:
            e = gen(ctx, rng.choice(["INTEGER", "TEXT"]))
            self.add(f"SELECT {e}, {t.key()} FROM {t.name}{where} ORDER BY 1 DESC, 2 LIMIT {rng.randint(1, 6)}")

    def order(self, t):
        if rng.random() < 0.25:
            return "", ""
        c = rng.choice([c for c in t.cols])
        d = rng.choice(["", " ASC", " DESC"])
        o = f" ORDER BY {c.name}{d}, {t.key()}" if c.name != t.key() else f" ORDER BY {t.key()}{d}"
        lim = ""
        if rng.random() < 0.35:
            lim = f" LIMIT {rng.randint(0, 8)}" + (f" OFFSET {rng.randint(0, 5)}" if rng.random() < 0.5 else "")
        return o, lim

    def aggs(self, ctx):
        out = []
        for _ in range(rng.randint(1, 4)):
            k = rng.choice(["INTEGER", "REAL", "TEXT"])
            cols = ctx.cols(k)
            c = rng.choice(cols) if cols else "1"
            f = rng.choice(["COUNT(*)", f"count({c})", f"sum({c})", f"min({c})", f"max({c})", f"avg({c})", f"total({c})",
                            f"count(DISTINCT {c})", f"sum({gen(ctx, 'INTEGER', 1)})"] if k != "TEXT" else
                           ["COUNT(*)", f"count({c})", f"min({c})", f"max({c})", f"count(DISTINCT {c})", f"group_concat({c})"])
            if f.startswith("group_concat"):
                f = "count(*)"  # group order inside groups is unordered in both; left out
            out.append(f)
        return ", ".join(out)

    def join_select(self, t, u):
        kind = rng.choice(["JOIN", "LEFT JOIN", "INNER JOIN"])
        ctx = Ctx([(t, "s"), (u, "t")])
        on = rng.choice([f"t.tname = s.team", f"t.id = s.points % 4", f"t.color = s.name"])
        exprs = [gen(ctx, rng.choice(["INTEGER", "TEXT"]), 1) for _ in range(rng.randint(1, 3))]
        where = f" WHERE {gen_bool(ctx, 1)}" if rng.random() < 0.5 else ""
        self.add(f"SELECT s.{t.key()}, t.id, {', '.join(exprs)} FROM {t.name} s {kind} {u.name} t ON {on}{where} ORDER BY s.{t.key()}, t.id")

    def update(self, t):
        ctx = Ctx([(t, None)])
        cols = [c for c in t.cols if not c.pk]
        sets = []
        for c in rng.sample(cols, rng.randint(1, min(2, len(cols)))):
            k = c.kind
            sets.append(f"{c.name} = {gen(ctx, k, 1)}")
        where = f" WHERE {gen_bool(ctx)}" if rng.random() < 0.85 else ""
        self.add(f"UPDATE {t.name} SET {', '.join(sets)}{where}")

    def delete(self, t):
        ctx = Ctx([(t, None)])
        self.add(f"DELETE FROM {t.name} WHERE {gen_bool(ctx)}")

    def upsert(self, t):
        uniq = [c for c in t.cols if c.unique or c.pk]
        if not uniq:
            return self.insert(t)
        c = rng.choice(uniq)
        cols = [x for x in t.cols if not x.pk or x is c]
        row = self.row_values(t, cols)
        for k, x in enumerate(cols):
            if x.pk:
                row[k] = rng.randint(1, 40)
            if x is c and row[k] is None:
                row[k] = rng.choice(WORDS) if x.kind == "TEXT" else rng.randint(1, 40)
        names = ", ".join(x.name for x in cols)
        vals = ", ".join(lit(x.kind, v) for x, v in zip(cols, row))
        ints = [x for x in t.cols if x.kind == "INTEGER" and not x.pk and x is not c]
        if ints and rng.random() < 0.8:
            x = rng.choice(ints)
            act = f"DO UPDATE SET {x.name} = coalesce({x.name}, 0) + coalesce(excluded.{x.name}, 1)"
            if rng.random() < 0.4:
                # a condition that compares excluded values (and text with a number column)
                y = rng.choice([z for z in t.cols if not z.pk] or [x])
                op = rng.choice(["<", ">=", "!=", "IS NOT"])
                act += f" WHERE excluded.{y.name} {op} {y.name} OR excluded.{x.name} = '{rng.randint(0, 9)}'"
        else:
            act = "DO NOTHING"
        self.add(f"INSERT INTO {t.name} ({names}) VALUES ({vals}) ON CONFLICT ({c.name}) {act}")


def build(i):
    tables = make_schema(i)
    b = Builder(tables)
    main = tables[0]
    for t in tables:
        b.add(t.ddl())
    b.add(main.ddl())  # already exists: error
    b.add(main.ddl(if_not_exists=True))
    idx_cols = [c.name for c in main.cols if c.kind in ("INTEGER", "TEXT") and not c.pk]
    b.add(f"CREATE INDEX {main.name}_by_{idx_cols[0]} ON {main.name} ({idx_cols[0]})")
    if len(idx_cols) > 1:
        b.add(f"CREATE INDEX IF NOT EXISTS {main.name}_by_{idx_cols[1]} ON {main.name} ({idx_cols[1]}, {idx_cols[0]})")
    teams = tables[1] if len(tables) > 1 and tables[1].name.startswith("teams") else None
    if teams:
        for k, tn in enumerate(TEAMS):
            b.add(f"INSERT INTO {teams.name} (tname, color) VALUES ({q(tn)}, {q(rng.choice(WORDS))})")
        b.add(f"INSERT INTO {teams.name} (tname) VALUES ('red')")  # unique violation
    for _ in range(14):
        b.insert(main)
    b.bad_insert(main)
    b.add(f"SELECT * FROM missing_{i}")
    b.add(f"SELECT nosuchcolumn FROM {main.name}")
    b.add(f"SELEC 1")
    b.add("SELECT 1 + 2, 7 / 2, -7 / 2, 7 % 3, -7 % 3, 7.0 / 2, 1 / 0, 'a' || 'b', NULL IS NULL, 3 > 2")
    others = [t for t in tables[1:] if not t.name.startswith("teams")]
    for t in others:
        for _ in range(6):
            b.insert(t)
    added = False
    while len(b.stmts) < PER - 2:
        r = rng.random()
        t = main if rng.random() < 0.8 or not others else rng.choice(others)
        if r < 0.45:
            b.select(t, teams if t is main else None)
        elif r < 0.62:
            b.insert(t)
        elif r < 0.72:
            b.update(t)
        elif r < 0.78:
            b.delete(t)
        elif r < 0.86:
            b.upsert(t)
        elif r < 0.88 and not added and i % 2 == 0:
            b.add(f"ALTER TABLE {main.name} ADD COLUMN extra INTEGER DEFAULT 7")
            main.cols.append(Col("extra", "INTEGER", default=7))
            added = True
        elif r < 0.9:
            b.bad_insert(t)
        else:
            b.select(t)
    if i % 4 == 1 and others:
        b.add(f"DROP TABLE {others[0].name}")
        b.add(f"SELECT * FROM {others[0].name}")
    while len(b.stmts) < PER:
        b.select(main)
    return tables, b.stmts[:PER]


def main():
    os.makedirs(OUT, exist_ok=True)
    corpus = []
    total = 0
    for i in range(SCHEMAS):
        tables, stmts = build(i)
        res = run(stmts, selects_only=True)
        total += len(res)
        corpus.append({"schema": i, "tables": [t.name for t in tables], "results": res})
        write_luau(OUT, i, "gen.py", [t.name for t in tables], [(r["sql"], r["params"]) for r in res])
    errors = write_json(OUT, corpus)
    print(f"{SCHEMAS} schemas, {total} statements ({errors} errors in SQLite), SQLite {sqlite3.sqlite_version}")


main()
