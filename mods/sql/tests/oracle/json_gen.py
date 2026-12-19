"""Generate a JSON-function corpus for sql and record SQLite's results.

usage: python -I json_gen.py <out dir> [schemas] [per] [seed]

Writes corpus_<i>.luau and corpus.json in the format of gen.py, for compare.py. Every
document is RFC 8259 JSON or text that SQLite also rejects: sql reads no JSON5. Strings
hold no U+0000 and no lone surrogates, which SQLite returns cut short or as invalid UTF-8.
"""
import json
import os
import random
import sqlite3
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from corpus import ESCAPE3, Statements, json_tag, q, run, write_json, write_luau  # noqa: E402

OUT = sys.argv[1]
SCHEMAS = int(sys.argv[2]) if len(sys.argv) > 2 else 20
PER = int(sys.argv[3]) if len(sys.argv) > 3 else 150
rng = random.Random(int(sys.argv[4]) if len(sys.argv) > 4 else 7)

KEYS = ["a", "b", "name", "score", "tags", "pos", "x", "y", "under_score", "a b", "c.d", "é", "1", "", "it's", "q\"t", "list", "n"]
STRS = ["ExamplePlayer", "hello", "", "a b", "line\nbreak", "tab\there", "quote\"d", "back\\slash", "café", "😀", "it's", "x/y", "é", "50%"]
# text that is not RFC JSON and that SQLite's JSON5 reader rejects too
MALFORMED = ["", "[1,2", "{\"a\" 1}", "[1 2]", "tru", "nul", "{\"a\":}", "[", "]", "{,}", "\"abc", "[1]]", "{\"a\":1}x", "1 2", "--1", "[\"a\" \"b\"]", "{\"a\":1 \"b\":2}"]
MAX_DEPTH = 5


def number():
    r = rng.random()
    if r < 0.35:
        return str(rng.randint(-50, 100))
    if r < 0.45:
        return rng.choice(["0", "-0", "9223372036854775807", "-9223372036854775808", "9223372036854775808", "12345678901234567890", "1E3", "1e-7", "-0.0", "2.50", "1e400", "-1.5e+10"])
    if r < 0.8:
        return repr(round(rng.uniform(-1000, 1000), rng.randint(0, 4)))
    return repr(rng.uniform(-1, 1) * 10 ** rng.randint(-20, 20))


def string():
    if rng.random() < 0.3:
        return rng.choice(["ExamplePlayer" + str(rng.randint(1, 99)), rng.choice(KEYS)])
    return rng.choice(STRS)


def value(depth):
    r = rng.random()
    if depth >= MAX_DEPTH or r < 0.45:
        k = rng.random()
        if k < 0.4:
            return ("num", number())
        if k < 0.75:
            return ("str", string())
        return ("lit", rng.choice(["true", "false", "null"]))
    if r < 0.72:
        return ("arr", [value(depth + 1) for _ in range(rng.randint(0, 5 if depth else 8))])
    keys = rng.sample(KEYS, rng.randint(0, 5))
    if keys and rng.random() < 0.1:
        keys.append(keys[0])  # a duplicate key: SQLite reads the first
    return ("obj", [(k, value(depth + 1)) for k in keys])


def text(v, pretty):
    kind, x = v
    sp = " " if pretty else ""
    if kind in ("num", "lit"):
        return x
    if kind == "str":
        s = json.dumps(x, ensure_ascii=rng.random() < 0.3)
        return s
    if kind == "arr":
        return "[" + ("," + sp).join(text(e, pretty) for e in x) + "]"
    return "{" + ("," + sp).join(json.dumps(k) + ":" + sp + text(e, pretty) for k, e in x) + "}"


def doc():
    r = rng.random()
    if r < 0.06:
        return rng.choice(MALFORMED)
    if r < 0.12:
        return text(value(MAX_DEPTH), False)
    v = ("obj", [(k, value(1)) for k in rng.sample(KEYS, rng.randint(1, 6))]) if rng.random() < 0.7 else value(0)
    t = text(v, rng.random() < 0.3)
    if rng.random() < 0.1:
        t = rng.choice([" ", "\n", "\t", "\r\n"]) + t + rng.choice([" ", "\n", ""])
    return t


def key_step(k):
    if k and all(c.isalnum() or c == "_" for c in k) and k.isascii():
        return "." + k
    return '."' + k + '"'


def paths(v, prefix="$", out=None):
    """Every path into a value, with its node."""
    if out is None:
        out = []
    out.append(prefix)
    kind, x = v
    if kind == "arr":
        for i, e in enumerate(x):
            paths(e, prefix + (f"[{i}]" if rng.random() < 0.8 else f"[#-{len(x) - i}]"), out)
    elif kind == "obj":
        for k, e in x:
            if '"' not in k:
                paths(e, prefix + key_step(k), out)
    return out


BAD_PATHS = ["a", "$.", "$x", "$[-1]", "$[1 ]", "$[ 0]", "$[#+1]", "$[]", "$[0", "$.a.", '$."a', "", "$$", "$ .a", "$[0]x", "$[#- 1]"]
MISSING_PATHS = ["$.nosuch", "$[99]", "$.a.b.c", "$[#]", "$[#-99]", "$.list[0].x", '$."a b"[0]', "$.b[", "$.é.x"]


def parsed(t):
    """The value tree for text t, or None when it is not JSON."""
    try:
        json.loads(t)
    except ValueError:
        return None
    return t


def tree_paths(t):
    """Paths into the document text t (re-parsed as our own tuple tree)."""
    def conv(o):
        if isinstance(o, dict):
            return ("obj", [(k, conv(e)) for k, e in o.items()])
        if isinstance(o, list):
            return ("arr", [conv(e) for e in o])
        return ("lit", "")
    return paths(conv(json.loads(t)))


def pick_path(docs):
    good = [d for d in docs if parsed(d) is not None]
    r = rng.random()
    if r < 0.72 and good:
        return rng.choice(tree_paths(rng.choice(good)))
    if r < 0.9:
        return rng.choice(MISSING_PATHS)
    return rng.choice(BAD_PATHS)


def arrow_rhs(docs):
    r = rng.random()
    if r < 0.5:
        return q(pick_path(docs))
    if r < 0.75:
        return q(rng.choice([k for k in KEYS if "'" not in k]))
    if r < 0.9:
        return str(rng.randint(-1, 4))
    return q(rng.choice(["[0]", "[#-1]", "0", "2", "x y", "[x]", "1.5"]))


def sql_value():
    r = rng.random()
    if r < 0.2:
        return str(rng.randint(-100, 100))
    if r < 0.35:
        return rng.choice(["1.5", "-0.0", "1e300", "0.1", "1.0/3", "2.0", "1e-7", "123456789.123456789", "100000000000000000000.0", "9e999"])
    if r < 0.55:
        return q(string())
    if r < 0.62:
        return "NULL"
    if r < 0.7:
        return rng.choice(["TRUE", "FALSE", "1 = 1"])
    if r < 0.8:
        return "json(" + q(text(value(3), False)) + ")"
    if r < 0.88:
        return "json_array(" + ", ".join(sql_value_flat() for _ in range(rng.randint(0, 3))) + ")"
    if r < 0.94:
        return "json_quote(" + q(string()) + ")"
    return q(text(value(3), False)) + " -> " + q("$")


def sql_value_flat():
    return rng.choice([str(rng.randint(-9, 9)), q(string()), "NULL", "2.5", "json('[1,2]')"])


def build(i):
    b = Statements()
    tname = f"docs_{i}"
    b.add(f"CREATE TABLE {tname} (id INTEGER PRIMARY KEY, doc TEXT, tag TEXT, n INTEGER, r REAL)")
    docs = []
    for k in range(rng.randint(10, 16)):
        d = doc()
        docs.append(d)
        if rng.random() < 0.3:
            b.add(f"INSERT INTO {tname} (doc, tag, n, r) VALUES (?, ?, ?, ?)", [d, string(), rng.randint(-5, 5), rng.uniform(-10, 10)])
        else:
            b.add(f"INSERT INTO {tname} (doc, tag, n, r) VALUES ({q(d)}, {q(string())}, {rng.randint(-5, 5)}, {round(rng.uniform(-10, 10), 3)})")
    valid_where = f"json_valid(doc)"
    while len(b.stmts) < PER:
        r = rng.random()
        p = pick_path(docs)
        if r < 0.08:
            b.add(f"SELECT id, json_valid(doc), json_type(doc) IS NULL FROM {tname} WHERE NOT json_valid(doc) OR id % 3 = 0 ORDER BY id")
        elif r < 0.16:
            b.add(f"SELECT id, json(doc) FROM {tname} WHERE {valid_where} ORDER BY id")
        elif r < 0.28:
            b.add(f"SELECT id, json_extract(doc, {q(p)}) FROM {tname} WHERE {valid_where} ORDER BY id")
        elif r < 0.34:
            ps = ", ".join(q(pick_path(docs)) for _ in range(rng.randint(2, 3)))
            b.add(f"SELECT id, json_extract(doc, {ps}) FROM {tname} WHERE {valid_where} ORDER BY id")
        elif r < 0.44:
            op = rng.choice(["->", "->>"])
            b.add(f"SELECT id, doc {op} {arrow_rhs(docs)} FROM {tname} WHERE {valid_where} ORDER BY id")
        elif r < 0.5:
            b.add(f"SELECT id, json_type(doc, {q(p)}), json_array_length(doc, {q(p)}) FROM {tname} WHERE {valid_where} ORDER BY id")
        elif r < 0.56:
            b.add(f"SELECT id, typeof(doc ->> {q(p)}), doc ->> {q(p)} FROM {tname} WHERE {valid_where} ORDER BY id")
        elif r < 0.62:
            b.add(f"SELECT json_array(id, tag, n, r, json_extract(doc, {q(p)})) FROM {tname} WHERE {valid_where} ORDER BY id")
        elif r < 0.67:
            b.add(f"SELECT json_object('id', id, 'tag', tag, 'r', r, 'v', doc -> {q(p)}) FROM {tname} WHERE {valid_where} ORDER BY id")
        elif r < 0.72:
            b.add(f"SELECT id, json_quote(tag), json_quote(r), json_quote(n), json_quote(doc -> {q(p)}) FROM {tname} WHERE {valid_where} ORDER BY id")
        elif r < 0.76:
            b.add(f"SELECT id FROM {tname} WHERE {valid_where} AND doc ->> {q(p)} > {rng.randint(-10, 10)} ORDER BY id")
        elif r < 0.79:
            b.add(f"SELECT id, doc ->> {q(p)} AS v FROM {tname} WHERE {valid_where} ORDER BY v, id")
        elif r < 0.81:
            b.add(f"UPDATE {tname} SET tag = doc ->> {q(p)} WHERE {valid_where} AND id % 2 = {rng.randint(0, 1)}")
        elif r < 0.83:
            d = doc()
            docs.append(d)
            b.add(f"INSERT INTO {tname} (doc, tag) VALUES (json_object('k', {q(string())}, 'v', json({q(d) if parsed(d) else q('[0]')})), 'made')")
        elif r < 0.9:
            vals = ", ".join(sql_value() for _ in range(rng.randint(0, 5)))
            fn = rng.choice(["json_array", "json_quote", "json_object"])
            if fn == "json_quote":
                vals = sql_value()
            elif fn == "json_object":
                n = rng.randint(0, 3)
                vals = ", ".join(f"{q(rng.choice(KEYS))}, {sql_value()}" for _ in range(n))
                if rng.random() < 0.1:
                    vals = rng.choice(["'a'", "1, 2", "NULL, 1", "'a', 1, 'b'"])
            b.add(f"SELECT {fn}({vals})")
        elif r < 0.94:
            d = doc()
            if rng.random() < 0.5:
                b.add("SELECT json_extract(?, ?), json_type(?, ?), json(?)", [d, p, d, p, d])
            else:
                b.add(f"SELECT json_valid({q(d)}), json_valid({q(d)}, {rng.choice([1, 2, 3, 5, 15, 0, 16, 'NULL'])})")
        elif r < 0.97:
            b.add(f"SELECT json(doc) FROM {tname} ORDER BY id")  # malformed rows fail the statement
        else:
            b.add(f"SELECT json_array_length({q(doc())}), json_type({q(doc())})")
    return [tname], b.stmts[:PER]


def main():
    os.makedirs(OUT, exist_ok=True)
    corpus = []
    total = 0
    for i in range(SCHEMAS):
        tables, stmts = build(i)
        res = run(stmts, selects_only=True, tag=json_tag)
        total += len(res)
        corpus.append({"schema": i, "tables": tables, "results": res})
        write_luau(OUT, i, "json_gen.py", tables, [(r["sql"], r["params"]) for r in res], escape=ESCAPE3)
    errors = write_json(OUT, corpus)
    print(f"{SCHEMAS} schemas, {total} statements ({errors} errors in SQLite), SQLite {sqlite3.sqlite_version}")


main()
