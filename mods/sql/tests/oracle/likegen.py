"""LIKE and GLOB oracle: random strings and patterns, with SQLite's answers, in gen.py's
corpus format: 20 schemas of 100 random LIKE and GLOB statements, then 10 more of GLOB
[...] sets (^, ranges, ] first, unclosed) and LIKE ... ESCAPE (letters of either case, %,
_, a multibyte character, and the escape at the end of the pattern).

usage: python -I likegen.py <outdir> [seed]
"""
import json, os, random, sqlite3, sys

out = sys.argv[1]
rng = random.Random(int(sys.argv[2]) if len(sys.argv) > 2 else 1)
os.makedirs(out, exist_ok=True)
con = sqlite3.connect(":memory:")


def rand_text(alpha, lo, hi):
    return "".join(rng.choice(alpha) for _ in range(rng.randint(lo, hi)))


def luastr(s):
    return '"' + "".join(c if c.isalnum() or c in " %_*?[]^-!.,;:" else "\\%d" % b for c in s for b in [ord(c)] if True) + '"'


def write(i, stmts, results):
    corpus.append({"schema": i, "tables": [], "results": results})
    with open(os.path.join(out, f"corpus_{i}.luau"), "w", encoding="utf-8", newline="\n") as f:
        f.write("return { tables = {}, stmts = {\n")
        for sql, params in stmts:
            f.write("\t{ %s, { %s } },\n" % (luastr(sql), ", ".join(luastr(p) for p in params)))
        f.write("} }\n")


def answer(sql, params, column):
    try:
        v = con.execute(sql, params).fetchone()[0]
        res = {"ok": True, "columns": [column], "rows": [["n" if v is None else f"i{v}"]], "changes": 0, "lastInsertId": 0}
    except sqlite3.Error as e:
        res = {"ok": False, "error": str(e)}
    res.update(sql=sql, params=params, ordered=True)
    return res


corpus = []
for i in range(20):
    stmts, results = [], []
    for _ in range(100):
        glob = rng.random() < 0.4
        s = rand_text("aAbB" + ("%_" if not glob else "*?") + "é", 0, 8)
        pat = rand_text("aAbB%" + ("_" if not glob else "*?[]^") + "é", 0, 6)
        op = "GLOB" if glob else rng.choice(["LIKE", "NOT LIKE"])
        sql = f"SELECT ? {op} ?"
        params = [s, pat]
        results.append(answer(sql, params, f"? {op} ?"))
        stmts.append((sql, params))
    write(i, stmts, results)

# sets and ESCAPE, from their own generator so the first 20 schemas stay as they were
rng2 = random.Random(1000 + (int(sys.argv[2]) if len(sys.argv) > 2 else 1))


def glob_set():
    items = []
    if rng2.random() < 0.3:
        items.append("^")
    if rng2.random() < 0.15:
        items.append("]")
    for _ in range(rng2.randint(0, 3)):
        r = rng2.random()
        if r < 0.35:
            a, b = sorted(rng2.sample("abcxyzé", 2)) if rng2.random() < 0.8 else rng2.sample("abcxyz", 2)
            items.append(a + "-" + b)
        elif r < 0.45:
            items.append("-")
        else:
            items.append(rng2.choice("abcABé^[*?"))
    close = "]" if rng2.random() < 0.9 else ""
    return "[" + "".join(items) + close


def glob_pattern():
    parts = []
    for _ in range(rng2.randint(0, 4)):
        r = rng2.random()
        if r < 0.35:
            parts.append(glob_set())
        elif r < 0.55:
            parts.append("*")
        elif r < 0.65:
            parts.append("?")
        else:
            parts.append(rng2.choice("abcB-]^é"))
    return "".join(parts)


for i in range(20, 30):
    stmts, results = [], []
    for _ in range(100):
        if rng2.random() < 0.5:
            s = "".join(rng2.choice("abcxyzAB-]^[é") for _ in range(rng2.randint(0, 4)))
            pat = glob_pattern()
            op = rng2.choice(["GLOB", "NOT GLOB"])
            sql, params, column = f"SELECT ? {op} ?", [s, pat], f"? {op} ?"
        else:
            esc = rng2.choice(["X", "x", "A", "a", "%", "_", "\\", "é", "!"])
            alpha = "aAxXb%_!é" + esc
            s = "".join(rng2.choice("aAxXb%_!é") for _ in range(rng2.randint(0, 5)))
            pat = "".join(rng2.choice(alpha + esc) for _ in range(rng2.randint(0, 6)))
            op = rng2.choice(["LIKE", "NOT LIKE"])
            sql, params, column = f"SELECT ? {op} ? ESCAPE ?", [s, pat, esc], f"? {op} ? ESCAPE ?"
        results.append(answer(sql, params, column))
        stmts.append((sql, params))
    write(i, stmts, results)

json.dump(corpus, open(os.path.join(out, "corpus.json"), "w", encoding="utf-8"))
print("30 schemas, 3000 LIKE/GLOB statements (1000 with sets or ESCAPE)")
