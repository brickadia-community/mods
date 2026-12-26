"""SQLite oracle for sql's IN (SELECT ...) on tables that are long enough for an index lookup, and
for a table that joins two others: a list of row ids, UNIQUE values, and values that many rows
have, short, empty, with repeats and NULLs, and longer than the table; of the column's type and of
another one (INTEGER against REAL, numbers against text); from a column, an expression, a join, a
WITH table, a compound select, and with DISTINCT, GROUP BY, LIMIT, and correlation; next to other
conditions, under OR and NOT, in ON, and in subqueries; in an UPDATE and a DELETE whose subquery
reads the table they change; and with an error inside. Writes the same corpus format as gen.py.

usage: python -I in_gen.py <out dir> [schemas] [statements per schema] [seed]

Each statement runs on SQLite as it is made, with foreign keys turned on. The hard cases are
counted from SQLite's answers, and the generator fails when one of them never came up. Every LIMIT
follows an ORDER BY with a total order. Left out: a subquery that fails where no row comes to it, as
SQLite may run it anyway.
"""
import os
import random
import sqlite3
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from corpus import lit, result, write_json, write_luau  # noqa: E402

OUT = sys.argv[1]
SCHEMAS = int(sys.argv[2]) if len(sys.argv) > 2 else 6
PER = int(sys.argv[3]) if len(sys.argv) > 3 else 220
SEED = int(sys.argv[4]) if len(sys.argv) > 4 else 1
rng = random.Random(SEED)

BIG = 2**53
hard = {name: 0 for name in [
    "a list of row ids", "a list of UNIQUE values", "a list of values that many rows have", "a list of reals", "a list for a column with no index", "an empty list", "a list with a NULL", "a list with repeats",
    "a list longer than a quarter of the table", "a list longer than the table", "a list that finds nothing", "INTEGER in REAL", "REAL in INTEGER", "a number in TEXT", "TEXT in numbers", "integers that are one REAL",
    "NOT IN", "NOT IN with a NULL", "OR around it", "NOT around it", "next to an equality", "next to an IN list", "next to a range of row ids", "two lists", "LIMIT", "DISTINCT", "GROUP BY", "a compound select", "a WITH table",
    "a subquery in FROM", "a join", "an expression", "correlated", "a list in a list", "in ON", "in ON of a LEFT JOIN", "in a correlated subquery", "correlated with a query two levels up", "by an alias", "in a result column", "a WITH RECURSIVE table",
    "UPDATE by it", "UPDATE of the column it reads", "UPDATE in its own SET", "UPDATE of rows that its SET reads", "UPDATE ... FROM", "UPDATE that fails", "DELETE by it", "DELETE from the table it reads", "DELETE with RETURNING", "an error inside", "an error inside, in a change",
    "INSERT ... SELECT by it", "one side of a joining table", "the other side", "both sides", "counts per side", "a pair added again", "a pair added once", "a pair changed by an upsert", "one side removed", "one side renumbered",
]}


class Schema:
    """s (id, name, team, score, tag, n), long, with an index on each column but n; l (id, i, r, t,
    x), which the lists come from; c (id, title, credits); and e (sid, cid, grade), which joins s
    and c."""

    def __init__(self, i):
        self.i = i
        self.s, self.l, self.c, self.e = [f"{n}{i}" for n in "slce"]
        self.con = sqlite3.connect(":memory:", isolation_level=None)
        self.con.execute("PRAGMA foreign_keys = ON")
        self.stmts = []
        self.results = []

    def add(self, sql, ordered=False):
        r = result(self.con, sql, None, ordered, not sql.startswith("CREATE"))
        if r["ok"]:
            # the statement's own rows, without those that actions changed
            r["changes"] = self.con.execute("SELECT changes()").fetchone()[0] if sql.startswith(("INSERT", "UPDATE", "DELETE")) else 0
        self.stmts.append((sql, None, ordered))
        self.results.append(r)
        return r

    def ask(self, sql):
        return self.con.execute(sql).fetchall()

    def setup(self):
        s, l, c, e = self.s, self.l, self.c, self.e
        for sql in [
            f"CREATE TABLE {s} (id INTEGER PRIMARY KEY, name TEXT UNIQUE, team INTEGER, score REAL, tag TEXT, n INTEGER) STRICT",
            f"CREATE TABLE {l} (id INTEGER PRIMARY KEY, i INTEGER, r REAL, t TEXT, x INTEGER) STRICT",
            f"CREATE TABLE {c} (id INTEGER PRIMARY KEY, title TEXT, credits INTEGER) STRICT",
            f"CREATE TABLE {e} (sid INTEGER REFERENCES {s} ON DELETE CASCADE, cid INTEGER REFERENCES {c} ON DELETE CASCADE ON UPDATE CASCADE, grade INTEGER, PRIMARY KEY (sid, cid)) STRICT",
            f"CREATE INDEX {s}_team ON {s} (team)",
            f"CREATE INDEX {s}_score ON {s} (score)",
            f"CREATE {'UNIQUE ' if self.i % 3 == 2 else ''}INDEX {s}_tag ON {s} (tag{', n, id' if self.i % 3 == 2 else ''})",
        ]:
            assert self.add(sql)["ok"], self.results[-1]
        self.fill()
        for _ in range(3):
            self.add(f"INSERT INTO {l} (i, r, t, x) VALUES " + ", ".join(self.item(x) for x in range(12)))
        # the smallest integer, which abs() fails on
        self.add(f"INSERT INTO {l} (i, x) VALUES (-9223372036854775807 - 1, 99)")
        self.add(f"INSERT INTO {c} VALUES " + ", ".join(f"({k}, 'c{k}', {rng.randint(1, 4)})" for k in range(1, 9)))
        self.pairs()

    def item(self, x):
        i = rng.choice([None, rng.randint(-5, 130), rng.randint(1, 90), rng.randint(1, 12), rng.randint(1, 12), BIG, BIG + 1])
        r = rng.choice([None, float(rng.randint(1, 12)), rng.randint(1, 40) / 2, rng.randint(1, 40) / 2, 0.1, float(BIG)])
        t = rng.choice([None, f"n{rng.randint(1, 99)}", f"n{rng.randint(1, 99)}", rng.choice("abcdefgh"), str(rng.randint(1, 12)), "05", "3.0", "", "N1"])
        return "(" + ", ".join(map(lit, [i, r, t, x])) + ")"

    def fill(self):
        """Fills s up to about 90 rows."""
        have = {r[0] for r in self.ask(f"SELECT id FROM {self.s}")}
        ids = [k for k in [*range(-3, 110), BIG - 1] if k not in have]
        rows = []
        for k in rng.sample(ids, max(0, min(len(ids), 90 - len(have)))):
            name = rng.choice([None, f"n{k}", f"n{k}", f"n{k}", str(k)])
            score = rng.choice([None, float(rng.randint(1, 12)), rng.randint(1, 40) / 2, rng.randint(1, 40) / 2])
            rows.append([k, name, rng.choice([None, *range(1, 13), BIG, BIG + 1]), score, rng.choice([None, *"abcdefgh", "1", "5", "05", "10", ""]), rng.randint(0, 9)])
        if rows:
            self.add(f"INSERT OR IGNORE INTO {self.s} VALUES " + ", ".join("(" + ", ".join(map(lit, r)) + ")" for r in rows))

    def pairs(self):
        sids = [r[0] for r in self.ask(f"SELECT id FROM {self.s}")]
        cids = [r[0] for r in self.ask(f"SELECT id FROM {self.c}")]
        if cids:
            rows = {(rng.choice(sids), rng.choice(cids)) for _ in range(70)}
            self.add(f"INSERT OR IGNORE INTO {self.e} VALUES " + ", ".join(f"({a}, {b}, {lit(rng.choice([None, 1, 2, 3, 4, 5]))})" for a, b in sorted(rows)))

    def state(self):
        self.add(f"SELECT * FROM {self.s} ORDER BY id", True)
        self.add(f"SELECT * FROM {self.e} ORDER BY sid, cid", True)


# --- lists ---------------------------------------------------------------------------------

LEFT = {"id": "i", "team": "i", "name": "t", "tag": "t", "score": "r", "n": "i"}
INDEXED = {"id": "a list of row ids", "name": "a list of UNIQUE values", "team": "a list of values that many rows have", "tag": "a list of values that many rows have", "score": "a list of reals", "n": "a list for a column with no index"}


def some(l=""):
    """A condition on the list's rows that leaves some of them, few or none."""
    x = f"{l}x"
    return rng.choice([f"{x} < {rng.randint(1, 4)}", f"{x} = {rng.randint(0, 11)}", f"{x} IN (1, {rng.randint(2, 11)})", f"{x} < 12", f"{x} > 200", f"{l}id <= {rng.randint(1, 9)}", f"{x} BETWEEN 2 AND 5 AND {l}id > 3"])


def listed(s, col):
    """A SELECT of one column for col, and the hard cases it is."""
    l = s.l
    mine = LEFT[col]
    k = mine if rng.random() < 0.8 else rng.choice("irt")
    cases = []
    if k != mine:
        cases.append({"ir": "INTEGER in REAL", "ri": "REAL in INTEGER"}.get(mine + k) or ("a number in TEXT" if k == "t" else "TEXT in numbers"))
    pick = rng.random()
    if pick < 0.5:
        out = f"SELECT {rng.choice([k, k, k, f'{l}.{k}', f'({k})', f'{k} AS id'])} FROM {l} WHERE {some()}"
    elif pick < 0.55:
        out = f"SELECT {k} FROM {l} WHERE x < 12" if k != "i" or rng.random() < 0.3 else f"SELECT id FROM {s.s} WHERE n <> {rng.randint(0, 9)}"
    elif pick < 0.6:
        cases.append("LIMIT")
        out = f"SELECT {k} FROM {l} WHERE x < 12 ORDER BY {k}{rng.choice(['', ' DESC'])}, id LIMIT {rng.randint(0, 9)}" + rng.choice(["", " OFFSET 3"])
    elif pick < 0.64:
        cases.append("DISTINCT")
        out = f"SELECT DISTINCT {k} FROM {l} WHERE {some()}"
    elif pick < 0.68:
        cases.append("GROUP BY")
        out = f"SELECT {rng.choice([k, f'max({k})', f'min({k})'])} FROM {l} WHERE {some()} GROUP BY {k} HAVING count(*) {rng.choice(['> 1', '= 1', '> 0'])}"
    elif pick < 0.73:
        cases.append("a compound select")
        out = f"SELECT {k} FROM {l} WHERE {some()} {rng.choice(['UNION', 'UNION ALL', 'EXCEPT', 'INTERSECT'])} SELECT {k} FROM {l} WHERE {some()}"
    elif pick < 0.77:
        cases.append("a subquery in FROM")
        out = f"SELECT v FROM (SELECT {k} AS v, x FROM {l} WHERE {some()}) WHERE x <> 3"
    elif pick < 0.81:
        cases.append("a WITH table")
        out = f"WITH w(v) AS (SELECT {k} FROM {l} WHERE {some()}) SELECT v FROM w"
    elif pick < 0.85:
        cases.append("a join")
        out = f"SELECT a.{k} FROM {l} AS a JOIN {l} AS b ON b.x = a.x WHERE {some('a.')}"
    elif pick < 0.89:
        cases.append("an expression")
        out = f"SELECT {rng.choice([f'+{k}', f'coalesce({k}, {k})', f'CAST({k} AS INTEGER)', f'CASE WHEN x > 2 THEN {k} END', '5', 'NULL'])} FROM {l} WHERE {some()}"
    elif pick < 0.95:
        cases.append("correlated")
        out = f"SELECT {k} FROM {l} WHERE x {rng.choice(['=', '<', '>'])} {s.s}.n"
    else:
        cases.append("a list in a list")
        out = f"SELECT {k} FROM {l} WHERE id IN (SELECT id FROM {l} WHERE {some()})"
    return out, cases


def term(s, col=None, q=""):
    """col IN (SELECT ...), and its hard cases."""
    col = col or rng.choice(["id", "id", "id", "team", "team", "name", "tag", "score", "n"])
    sel, cases = listed(s, col)
    cases.append(INDEXED[col])
    if "correlated" not in cases:
        got = [r[0] for r in s.ask(sel)]
        total = s.ask(f"SELECT count(*) FROM {s.s}")[0][0]
        found = s.ask(f"SELECT count(*) FROM {s.s} WHERE {col} IN ({sel})")[0][0]
        distinct = set(got) - {None}
        for name, is_it in [("an empty list", not got), ("a list with a NULL", None in got), ("a list with repeats", len(got) > len(set(got))), ("a list that finds nothing", distinct and not found),
                            ("a list longer than a quarter of the table", len(distinct) > total // 4), ("integers that are one REAL", BIG in distinct and BIG + 1 in distinct)]:
            if is_it:
                cases.append(name)
    left = q + col if q else rng.choice([col, col, col, f"({col})", f"{s.s}.{col}"])
    return f"{left} IN ({sel})", cases


def note(cases, r):
    for name in cases:
        hard[name] += r["ok"]


# --- statements ----------------------------------------------------------------------------


def f_where(s):
    t, cases = term(s)
    pick = rng.random()
    if pick < 0.35:
        w = t
    elif pick < 0.45:
        w = f"{t} AND n {rng.choice(['<', '>', '<>'])} {rng.randint(0, 9)}"
    elif pick < 0.55:
        w = f"n % 2 = 0 AND {t} AND score IS NOT NULL"
    elif pick < 0.62:
        w = f"{t} OR {rng.choice(['id = 7', 'team = 3', 'n = 1', 'id IS NULL'])}"
        cases.append("OR around it")
    elif pick < 0.67:
        w = f"NOT ({t})"
        cases.append("NOT around it")
    elif pick < 0.74:
        w = t.replace(" IN (", " NOT IN (", 1)
        cases.append("NOT IN")
        if "a list with a NULL" in cases:
            cases.append("NOT IN with a NULL")
    elif pick < 0.8:
        w = f"{rng.choice(['team = 7', 'id = 12', 'n = 3 AND team = 2', 'name = ' + lit('n9')])} AND {t}"
        cases.append("next to an equality")
    elif pick < 0.85:
        w = f"{t} AND {rng.choice(['id', 'team'])} IN (1, 2, 5, 9, NULL)"
        cases.append("next to an IN list")
    elif pick < 0.9:
        w = f"{rng.choice(['id BETWEEN 1 AND 5', 'id > 40', 'id < 9 AND id > 2', '20 >= id'])} AND {t}"
        cases.append("next to a range of row ids")
    else:
        t2, more = term(s)
        w = f"{t} AND {t2}"
        cases += [*more, "two lists"]
    q = rng.choice(["SELECT id, name, team FROM {} WHERE {}", "SELECT * FROM {} WHERE {}", "SELECT count(*), sum(n), min(id) FROM {} WHERE {}", "SELECT n, count(*) FROM {} WHERE {} GROUP BY n",
                    "SELECT id FROM {} WHERE {} ORDER BY id LIMIT 5", "SELECT id FROM {} WHERE {} ORDER BY n DESC, id DESC LIMIT 4 OFFSET 2", "SELECT DISTINCT team FROM {} WHERE {}"])
    note(cases, s.add(q.format(s.s, w), "ORDER BY" in q))


def f_place(s):
    """The IN in other places than WHERE."""
    pick = rng.randrange(9)
    if pick == 8:
        col = rng.choice(["id", "team"])
        r = s.add(f"SELECT c.id, (SELECT count(*) FROM {s.s} AS a WHERE a.{col} IN (SELECT i FROM {s.l} WHERE x = c.credits)) FROM {s.c} AS c")
        cases = ["correlated with a query two levels up"]
    elif pick == 0:
        t, cases = term(s, q="a.")
        t = t.replace(f"{s.s}.n", "a.n")
        r = s.add(f"SELECT c.id, a.id FROM {s.c} AS c JOIN {s.s} AS a ON {t} AND a.n = c.id")
        cases.append("in ON")
    elif pick == 1:
        t, cases = term(s, q="a.")
        t = t.replace(f"{s.s}.n", "a.n")
        r = s.add(f"SELECT c.id, a.id FROM {s.c} AS c LEFT JOIN {s.s} AS a ON {t} AND a.n = c.id")
        cases.append("in ON of a LEFT JOIN")
    elif pick == 2:
        t, cases = term(s, q="a.")
        t = t.replace(f"{s.s}.n", "a.n")
        r = s.add(f"SELECT c.id, (SELECT count(*) FROM {s.s} AS a WHERE {t} AND a.n = c.credits) FROM {s.c} AS c")
        cases.append("in a correlated subquery")
    elif pick == 3:
        t, cases = term(s, rng.choice(["id", "team", "name"]))
        col = t[:t.index(" IN")].strip("()").split(".")[-1]
        r = s.add(f"SELECT {col} AS z, n FROM {s.s} WHERE z{t[t.index(' IN'):]}")
        cases.append("by an alias")
    elif pick == 4:
        t, cases = term(s)
        r = s.add(f"SELECT id, {t} AS found FROM {s.s} WHERE {rng.choice(['found', 'n < 4', 'found AND n < 5', 'found IS NULL'])}")
        cases.append("in a result column")
    elif pick == 5:
        n = rng.randint(1, 20)
        r = s.add(f"SELECT id, name FROM {s.s} WHERE id IN (WITH RECURSIVE k(i) AS (SELECT {n} UNION ALL SELECT i + 7 FROM k WHERE i < {n + rng.choice([20, 60, 300])}) SELECT i FROM k)")
        cases = ["a WITH RECURSIVE table"]
    elif pick == 6:
        r = s.add(f"SELECT id, x FROM {s.l} WHERE i IN (SELECT id FROM {s.s}) AND x < 12")
        cases = ["a list longer than the table"]
    else:
        t, cases = term(s, rng.choice(["id", "team"]))
        r = s.add(f"INSERT INTO {s.l} (i, r, t, x) SELECT id, score, name, 50 FROM {s.s} WHERE {t} AND n < 5")
        cases.append("INSERT ... SELECT by it")
        note(cases, r)
        cases = []
        r = s.add(f"SELECT i, r, t FROM {s.l} WHERE x = 50")
        s.add(f"DELETE FROM {s.l} WHERE x = 50")
    note(cases, r)


def f_change(s):
    pick = rng.randrange(10)
    a = s.s
    if pick == 0:
        t, cases = term(s)
        r = s.add(f"UPDATE {a} SET n = n + 1 WHERE {t}")
        cases.append("UPDATE by it")
    elif pick == 1:
        r = s.add(f"UPDATE {a} SET team = team + 1 WHERE team IN (SELECT team FROM {a} WHERE n = {rng.randint(0, 9)} AND team < 12)")
        cases = ["UPDATE of the column it reads"]
    elif pick == 2:
        r = s.add(f"UPDATE {a} SET id = id + 200 WHERE id IN (SELECT id FROM {a} WHERE team = {rng.randint(1, 12)} AND id < 100)")
        s.add(f"UPDATE {a} SET id = id - 200 WHERE id IN (SELECT id FROM {a} WHERE id > 190 AND id < 9000)")
        cases = ["UPDATE of the column it reads"]
    elif pick == 3:
        r = s.add(f"UPDATE {a} SET n = (SELECT count(*) FROM {s.c} AS b WHERE b.id IN (SELECT i FROM {s.l} WHERE {some()}) AND b.credits < {a}.n) WHERE n < 6")
        cases = ["UPDATE in its own SET"]
    elif pick == 9:
        # each row counts what the rows before it have become
        r = s.add(f"UPDATE {a} SET team = (SELECT count(*) % 12 FROM {a} AS b WHERE b.team IN (SELECT i FROM {s.l} WHERE {some()}) AND b.n <= {a}.n) WHERE n < 6")
        cases = ["UPDATE of rows that its SET reads"]
    elif pick == 4:
        t, cases = term(s, q="a.")
        t = t.replace(f"{a}.n", "a.n")
        r = s.add(f"UPDATE {a} AS a SET n = c.credits FROM {s.c} AS c WHERE {t} AND c.id = a.team")
        cases.append("UPDATE ... FROM")
    elif pick == 5:
        t, cases = term(s)
        r = s.add(f"UPDATE {a} SET name = 'same' WHERE {t}")
        if r["ok"]:
            s.add(f"UPDATE {a} SET name = NULL WHERE name = 'same'")
        else:
            hard["UPDATE that fails"] += 1
        cases = []
    elif pick == 6:
        t, cases = term(s)
        r = s.add(f"DELETE FROM {a} WHERE {t} AND n < 5")
        cases.append("DELETE by it")
    elif pick == 7:
        r = s.add(f"DELETE FROM {a} WHERE {rng.choice(['id', 'team', 'score'])} IN (SELECT {rng.choice(['id', 'team'])} FROM {a} WHERE n = {rng.randint(0, 9)})")
        cases = ["DELETE from the table it reads"]
    else:
        t, cases = term(s, "id")
        r = s.add(f"DELETE FROM {a} WHERE {t} RETURNING id, name, (SELECT count(*) FROM {s.c})")
        cases.append("DELETE with RETURNING")
    note(cases, r)
    s.state()
    s.fill()


def f_error(s):
    # abs() fails on the row with x = 99
    bad = f"SELECT i FROM {s.l} WHERE abs(i) > {rng.randint(0, 5)}"
    if rng.random() < 0.6:
        r = s.add(f"SELECT id FROM {s.s} WHERE {rng.choice(['id', 'team', 'n'])} IN ({bad}){rng.choice(['', ' OR id = 3', ' AND n < 20'])}")
        hard["an error inside"] += not r["ok"]
    else:
        r = s.add(rng.choice([f"DELETE FROM {s.s} WHERE id IN ({bad})", f"UPDATE {s.s} SET n = 0 WHERE team IN ({bad})"]))
        hard["an error inside, in a change"] += not r["ok"]
        s.state()


def f_join(s):
    """What a table that joins two others is asked, from either side, and its changes."""
    a, c, e = s.s, s.c, s.e
    sid = rng.choice([r[0] for r in s.ask(f"SELECT sid FROM {e}")] or [1])
    cid = rng.randint(1, 9)
    pick = rng.randrange(10)
    if pick == 0:
        r = s.add(rng.choice([f"SELECT c.title, e.grade FROM {e} AS e JOIN {c} AS c ON c.id = e.cid WHERE e.sid = {sid} ORDER BY c.id",
                              f"SELECT c.title FROM {c} AS c JOIN {e} AS e ON e.cid = c.id WHERE e.sid = {sid} ORDER BY c.id",
                              f"SELECT title FROM {c} WHERE id IN (SELECT cid FROM {e} WHERE sid = {sid}) ORDER BY id"]), True)
        hard["one side of a joining table"] += r["ok"] and len(r["rows"]) > 0
    elif pick == 1:
        r = s.add(rng.choice([f"SELECT s.name, e.grade FROM {e} AS e JOIN {a} AS s ON s.id = e.sid WHERE e.cid = {cid} ORDER BY s.id",
                              f"SELECT name FROM {a} WHERE id IN (SELECT sid FROM {e} WHERE cid = {cid}) ORDER BY id",
                              f"SELECT name FROM {a} WHERE id IN (SELECT sid FROM {e} WHERE cid = {cid} AND grade > 2) AND n < 7 ORDER BY id"]), True)
        hard["the other side"] += r["ok"] and len(r["rows"]) > 0
    elif pick == 2:
        r = s.add(rng.choice([f"SELECT s.id, c.id FROM {e} AS e JOIN {a} AS s ON s.id = e.sid JOIN {c} AS c ON c.id = e.cid WHERE c.credits > 2",
                              f"SELECT id FROM {a} WHERE id IN (SELECT sid FROM {e} WHERE cid = {cid}) AND id IN (SELECT sid FROM {e} WHERE cid = {rng.randint(1, 9)})",
                              f"SELECT id FROM {a} WHERE id IN (SELECT sid FROM {e} WHERE cid IN (SELECT cid FROM {e} WHERE sid = {sid})) AND id <> {sid}",
                              f"SELECT id FROM {a} WHERE id NOT IN (SELECT sid FROM {e})"]))
        hard["both sides"] += r["ok"] and len(r["rows"]) > 0
    elif pick == 3:
        r = s.add(rng.choice([f"SELECT c.id, count(e.sid) AS n, avg(e.grade) FROM {c} AS c LEFT JOIN {e} AS e ON e.cid = c.id GROUP BY c.id ORDER BY n DESC, c.id",
                              f"SELECT s.id, count(e.cid) FROM {a} AS s LEFT JOIN {e} AS e ON e.sid = s.id GROUP BY s.id ORDER BY s.id",
                              f"SELECT cid, count(*) FROM {e} GROUP BY cid HAVING count(*) > 3 ORDER BY cid",
                              f"SELECT count(*) FROM {e} WHERE cid = {cid}"]), True)
        hard["counts per side"] += r["ok"] and len(r["rows"]) > 0
    elif pick in (4, 5):
        have = s.ask(f"SELECT sid, cid FROM {e}")
        x, y = rng.choice(have) if have and rng.random() < 0.5 else (sid, cid)
        do = rng.choice([" ON CONFLICT DO NOTHING", " ON CONFLICT (sid, cid) DO NOTHING", " ON CONFLICT (sid, cid) DO UPDATE SET grade = excluded.grade"])
        r = s.add(rng.choice([f"INSERT OR IGNORE INTO {e} VALUES ({x}, {y}, 9)", f"INSERT INTO {e} VALUES ({x}, {y}, 9){do}", f"INSERT INTO {e} (sid, cid) VALUES ({x}, {y})"]))
        again = (x, y) in have
        hard["a pair added again"] += again and (not r["ok"] or r["changes"] == 0)
        hard["a pair added once"] += not again and r["ok"]
        hard["a pair changed by an upsert"] += again and r["ok"] and r["changes"] == 1
        s.add(f"SELECT * FROM {e} WHERE sid = {x} AND cid = {y}")
    elif pick == 6:
        r = s.add(rng.choice([f"DELETE FROM {a} WHERE id = {sid}", f"DELETE FROM {c} WHERE id = {cid}", f"DELETE FROM {e} WHERE cid = {cid}", f"DELETE FROM {e} WHERE sid = {sid} AND cid = {cid}",
                              f"DELETE FROM {e} WHERE sid IN (SELECT id FROM {a} WHERE team = {rng.randint(1, 12)})"]))
        hard["one side removed"] += r["ok"] and r["changes"] > 0
        s.state()
        s.add(f"INSERT OR IGNORE INTO {c} VALUES ({cid}, 'c{cid}', {rng.randint(1, 4)})")
        s.fill()
    elif pick == 7:
        r = s.add(f"UPDATE {c} SET id = id + 20 WHERE id IN (SELECT cid FROM {e} WHERE sid = {sid})")
        hard["one side renumbered"] += r["ok"] and r["changes"] > 0
        s.state()
        s.add(f"UPDATE {c} SET id = id - 20 WHERE id > 20")
    else:
        s.pairs()


FORMS = [(f_where, 12), (f_place, 5), (f_change, 3), (f_error, 1), (f_join, 6)]


def main():
    os.makedirs(OUT, exist_ok=True)
    corpus = []
    total = 0
    for i in range(SCHEMAS):
        s = Schema(i)
        s.setup()
        for _ in range(PER):
            rng.choices(FORMS, [w for _, w in FORMS])[0][0](s)
        s.state()
        total += len(s.results)
        tables = [s.s, s.l, s.c, s.e]
        corpus.append({"schema": i, "tables": tables, "results": s.results})
        write_luau(OUT, i, "in_gen.py", tables, s.stmts)
    errors = write_json(OUT, corpus)
    none = [k for k, n in hard.items() if n == 0]
    if none:
        sys.exit("no statement came up for: " + ", ".join(none))
    print(f"{len(corpus)} schemas, {total} statements ({errors} errors in SQLite), SQLite {sqlite3.sqlite_version}")
    if "--count" in sys.argv:
        for k, n in hard.items():
            print(f"{n:6} {k}")


main()
