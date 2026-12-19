"""SQLite oracle for sql's JSON functions that change documents and gather rows: json_set,
json_insert, json_replace, json_remove, json_patch, json_group_array, json_group_object,
json_error_position, and json_pretty. Writes the same corpus format as gen.py.

usage: python -I json_edit_gen.py <out dir> [schemas] [per] [seed]

As in json_gen.py, every document is RFC 8259 JSON or text that SQLite also rejects.
json_pretty is newer than some Python builds' SQLite: its statements are run by the
sqlite3 command line tool when Python's SQLite lacks it, and left out when neither has it.
"""
import json
import os
import random
import shutil
import sqlite3
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from corpus import ESCAPE3, Statements, json_tag, q, run, write_json, write_luau  # noqa: E402

OUT = sys.argv[1]
SCHEMAS = int(sys.argv[2]) if len(sys.argv) > 2 else 8
PER = int(sys.argv[3]) if len(sys.argv) > 3 else 120
rng = random.Random(int(sys.argv[4]) if len(sys.argv) > 4 else 1)

KEYS = ["a", "b", "name", "score", "tags", "pos", "x", "y", "a b", "c.d", "é", "1", "", "it's", "q\"t", "list", "n"]
STRS = ["ExamplePlayer", "hello", "", "a b", "line\nbreak", "quote\"d", "back\\slash", "café", "😀", "it's", "x/y", "50%"]
MALFORMED = ["", "[1,2", "{\"a\" 1}", "[1 2]", "tru", "nul", "{\"a\":}", "[", "]", "{,}", "\"abc", "[1]]", "{\"a\":1}x", "1 2", "--1", "[\"a\" \"b\"]", "{\"a\":1 \"b\":2}"]
MAX_DEPTH = 4


def number():
    r = rng.random()
    if r < 0.45:
        return str(rng.randint(-50, 100))
    if r < 0.55:
        return rng.choice(["0", "-0", "9223372036854775807", "12345678901234567890", "1E3", "1e-7", "-0.0", "2.50", "-1.5e+10"])
    return repr(round(rng.uniform(-1000, 1000), rng.randint(0, 4)))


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
        return ("arr", [value(depth + 1) for _ in range(rng.randint(0, 4 if depth else 6))])
    keys = rng.sample(KEYS, rng.randint(0, 4))
    if keys and rng.random() < 0.1:
        keys.append(keys[0])  # a duplicate key
    return ("obj", [(k, value(depth + 1)) for k in keys])


def text(v, pretty=False):
    kind, x = v
    sp = " " if pretty else ""
    if kind in ("num", "lit"):
        return x
    if kind == "str":
        return json.dumps(x, ensure_ascii=rng.random() < 0.3)
    if kind == "arr":
        return "[" + ("," + sp).join(text(e, pretty) for e in x) + "]"
    return "{" + ("," + sp).join(json.dumps(k) + ":" + sp + text(e, pretty) for k, e in x) + "}"


def doc():
    r = rng.random()
    if r < 0.05:
        return rng.choice(MALFORMED)
    if r < 0.12:
        return text(value(MAX_DEPTH))
    v = ("obj", [(k, value(1)) for k in rng.sample(KEYS, rng.randint(1, 5))]) if rng.random() < 0.75 else value(0)
    return text(v, rng.random() < 0.3)


def key_step(k):
    if k and all(c.isalnum() or c == "_" for c in k) and k.isascii():
        return "." + k
    return '."' + k + '"'


def paths(v, prefix="$", out=None):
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


def conv(o):
    if isinstance(o, dict):
        return ("obj", [(k, conv(e)) for k, e in o.items()])
    if isinstance(o, list):
        return ("arr", [conv(e) for e in o])
    return ("lit", "")


def parsed(t):
    try:
        return json.loads(t)
    except ValueError:
        return None


BAD_PATHS = ["a", "$.", "$x", "$[-1]", "$[]", "$[0", "$.a.", '$."a', "", "$$", "$[0]x", "$[#+1]"]
NEW_PATHS = ["$.new", "$.a.b", "$.new.deep", "$.new[0]", "$[#]", "$.tags[#]", "$[99]", "$.list[0].x",
             '$."a b".c', "$.x[#]", "$[0].z", "$.é", "$.n[2]", "$.a[1]", "$[#-1]", "$[#-99]", "$.score.v"]


def pick_path(docs):
    good = [d for d in docs if parsed(d) is not None]
    r = rng.random()
    if r < 0.6 and good:
        return rng.choice(paths(conv(json.loads(rng.choice(good)))))
    if r < 0.93:
        return rng.choice(NEW_PATHS)
    return rng.choice(BAD_PATHS)


def sql_value():
    r = rng.random()
    if r < 0.2:
        return str(rng.randint(-100, 100))
    if r < 0.3:
        return rng.choice(["1.5", "-0.0", "1e300", "0.1", "1.0/3", "2.0", "9e999"])
    if r < 0.5:
        return q(string())
    if r < 0.57:
        return "NULL"
    if r < 0.62:
        return rng.choice(["TRUE", "FALSE"])
    if r < 0.75:
        return "json(" + q(text(value(3))) + ")"
    if r < 0.82:
        return "json_array(" + ", ".join(rng.choice(["1", "'x'", "NULL", "2.5"]) for _ in range(rng.randint(0, 3))) + ")"
    if r < 0.88:
        return "json_object('k', " + rng.choice(["1", "'v'", "json('[]')", "NULL"]) + ")"
    if r < 0.93:
        return q(text(value(3)))  # JSON text as an SQL string: goes in as a string
    return "doc -> " + q(rng.choice(["$", "$.a", "$.tags", "$[0]"]))


def patch_doc():
    r = rng.random()
    if r < 0.15:
        return text(value(2))
    keys = rng.sample(KEYS, rng.randint(0, 4))
    parts = []
    for k in keys:
        kind = rng.random()
        if kind < 0.3:
            parts.append((k, ("lit", "null")))
        elif kind < 0.55:
            parts.append((k, ("obj", [(k2, rng.choice([("lit", "null"), ("num", number()), ("str", string())])) for k2 in rng.sample(KEYS, rng.randint(0, 3))])))
        else:
            parts.append((k, value(2)))
    return text(("obj", parts))


# json_error_position cases: SQLite's parser reads JSON5, so some of these give 0
ERRPOS = ["12x", "[12x]", "-", "[-]", "1.", "[1.]", "01", "[01]", "1e", "[1e]", "truex", "[truex]",
          "nullx", "\"abc", "\"a\\q\"", "[1,]", "{\"a\":1,}", "[0x1]", "NaN", "{\"a\"}", "{\"a\":}",
          "{1:2}", "[1 2]", "[nul]", "  [tr", "x", "[x]", "[[1]", "\"\u0001\"", "[1]  ", "[ -x]", "[--1]",
          "+1", "[+1]", ".5", "[.5]", "\"\\u12\"", "[1,2,]x", "{a:1}", "{'a':'b'}", "[1 /* c */]",
          "[1 // c\n]", "[Infinity, -Infinity, +inf]", "{\"😀\":1,}", "[\"\\x41\"]", "{ 1:2}",
          "[1,,2]", "{,}", "{\"a\" : 1 , }", "[1e5, 1E+5, 1e-5, 1.5e]", "[\u00a01]", "[0x]", "[-0x1F]",
          "{\"a\":1}}", "\t[1]\n", "[\"a\" \"b\"]", "[true,false,null]x", "{\"a\":[1,{\"b\":2]}}"]


def errpos_stmts():
    cases = list(ERRPOS)
    # broken documents: a character taken out of, or put into, valid JSON
    for _ in range(140):
        d = doc()
        k = rng.randrange(len(d) + 1)
        if rng.random() < 0.5 and d:
            d = d[:k] + d[k + 1:]
        else:
            d = d[:k] + rng.choice("[]{}:,\" 'x0-.e/") + d[k:]
        cases.append(d)
    return [("SELECT json_error_position(?), json_error_position(" + q(d) + ")", [d], False) for d in cases]


def build(i):
    b = Statements()
    t = f"jd_{i}"
    b.add(f"CREATE TABLE {t} (id INTEGER PRIMARY KEY, doc TEXT, g INTEGER, k TEXT, v TEXT)")
    docs = []
    for _ in range(rng.randint(8, 12)):
        d = doc()
        docs.append(d)
        b.add(f"INSERT INTO {t} (doc, g, k, v) VALUES (?, ?, ?, ?)",
              [d, rng.randint(0, 3), rng.choice(KEYS + [None]), rng.choice([string(), None, str(rng.randint(0, 9))])])
    valid = "json_valid(doc)"
    while len(b.stmts) < PER:
        r = rng.random()
        fn = rng.choice(["json_set", "json_insert", "json_replace"])
        if r < 0.3:
            pairs = ", ".join(f"{q(pick_path(docs))}, {sql_value()}" for _ in range(rng.randint(1, 3)))
            b.add(f"SELECT id, {fn}(doc, {pairs}) FROM {t} WHERE {valid} ORDER BY id")
        elif r < 0.38:
            d = rng.choice(docs + [doc()])
            b.add(f"SELECT {fn}(?, ?, ?), {fn}(?, ?, json(?))", [d, pick_path(docs), rng.choice([1, "x", None, 2.5]), d, pick_path(docs), "[1,{\"z\":2}]"])
        elif r < 0.5:
            ps = ", ".join(q(pick_path(docs)) for _ in range(rng.randint(1, 3)))
            b.add(f"SELECT id, json_remove(doc, {ps}) FROM {t} WHERE {valid} ORDER BY id")
        elif r < 0.62:
            b.add(f"SELECT id, json_patch(doc, {q(patch_doc())}) FROM {t} WHERE {valid} ORDER BY id")
        elif r < 0.67:
            a, p = patch_doc(), patch_doc()
            b.add(f"SELECT json_patch({q(a)}, {q(p)}), json_patch(json_patch({q(a)}, {q(p)}), {q(patch_doc())})")
        elif r < 0.74:
            col = rng.choice(["doc", "k", "v", "g", "id", "json(doc)", "doc -> '$.a'", "json_quote(v)", "json_array(id, k)"])
            where = rng.choice(["", f" WHERE {valid}", " WHERE g = 1", " WHERE id < 0"])
            if "doc" in col and valid not in where:
                where = f" WHERE {valid}"
            dist = "DISTINCT " if rng.random() < 0.15 and "(" not in col else ""
            if rng.random() < 0.5:
                b.add(f"SELECT g, json_group_array({dist}{col}) FROM {t}{where} GROUP BY g ORDER BY g")
            else:
                b.add(f"SELECT json_group_array({dist}{col}) FROM {t}{where}", None, False)
        elif r < 0.8:
            key = rng.choice(["k", "v", "'fixed'", "CAST(id AS TEXT)", "g", "NULL"])
            val = rng.choice(["v", "id", "doc -> '$'", "json(doc)", "NULL", "json_group_array(id)"[:0] or "g * 1.5"])
            where = rng.choice([f" WHERE {valid}", " WHERE k IS NOT NULL", " WHERE id < 0", ""])
            if "doc" in val and valid not in where:
                where = f" WHERE {valid}"
            if rng.random() < 0.5:
                b.add(f"SELECT g, json_group_object({key}, {val}) FROM {t}{where} GROUP BY g ORDER BY g")
            else:
                b.add(f"SELECT json_group_object({key}, {val}) FROM {t}{where}", None, False)
        elif r < 0.86:
            d = rng.choice(MALFORMED + docs + [doc(), " [1, 2 ", "{\"a\":[1,{\"b\":}]}", "[1,2,3]x", "\"\\q\"", "[\"é\" 1]", "{\"😀\" 1}"])
            b.add("SELECT json_error_position(?), json_error_position(" + q(d) + ")", [d])
        elif r < 0.9:
            d = rng.choice(docs)
            b.add(f"UPDATE {t} SET doc = {fn}(doc, {q(pick_path(docs))}, {sql_value()}) WHERE {valid} AND id % 3 = {rng.randint(0, 2)}")
            b.add(f"SELECT id, doc FROM {t} ORDER BY id")
        elif r < 0.93:
            b.add(f"SELECT json_array_length(json_group_array(id)), json_type(json_group_object(CAST(id AS TEXT), g)) FROM {t}", None, False)
        elif r < 0.96:
            b.add(f"SELECT json_object('all', json_group_array(g)), json_array(json_group_object('k', id)) FROM {t}", None, False)
        else:
            b.add(rng.choice([
                "SELECT json_set('{}')", "SELECT json_set('{}', '$.a')", "SELECT json_insert()",
                "SELECT json_replace('{}', '$.a', 1, '$.b')", "SELECT json_remove('[1,2]')",
                "SELECT json_remove()", "SELECT json_patch('{}')", "SELECT json_patch('{}', '{}', '{}')",
                "SELECT json_group_array()", "SELECT json_group_object('a')",
                "SELECT json_error_position()", "SELECT json_error_position('[]', 1)",
                "SELECT json_set(NULL, '$.a', 1), json_set('{}', NULL, 1), json_set('{}', '$.a', NULL)",
                "SELECT json_remove(NULL, '$'), json_remove('[1]', NULL), json_remove('[1,2]', '$')",
                "SELECT json_patch(NULL, '{}'), json_patch('{}', NULL), json_patch('[1]', '[2]')",
                "SELECT json_error_position(NULL), json_error_position(12), json_error_position(1.5)",
                "SELECT json_set('[1,2,3]', '$[1]', 'x', '$[1]', 'y'), json_insert('[1]', '$[#]', 2, '$[#]', 3)",
                "SELECT json_remove('[0,1,2,3]', '$[1]', '$[1]'), json_remove('{\"a\":1,\"a\":2}', '$.a')",
                "SELECT json_set('{\"a\":1,\"a\":2}', '$.a', 9), json_replace('{\"a\":{\"b\":1}}', '$.a.b.c', 2)",
                "SELECT json_set('1', '$.a', 2), json_set('[]', '$.a', 1), json_set('{}', '$[0]', 1)",
                "SELECT json_set('{\"a\":[]}', '$.a[0][0]', 1), json_set('{}', '$.a.b[#]', 1)",
            ]), None, False)
    return [t], b.stmts[:PER]


def pretty_stmts():
    """json_pretty over documents, with and without an indent."""
    stmts = []
    for _ in range(40):
        d = doc()
        if rng.random() < 0.5:
            stmts.append(f"SELECT json_pretty({q(d)})")
        else:
            ind = rng.choice(["''", "' '", "'\t'", "'--'", "NULL", "2", "'abc'"])
            stmts.append(f"SELECT json_pretty({q(d)}, {ind})")
    stmts += [
        "SELECT json_pretty('[]'), json_pretty('{}'), json_pretty('[[],{}]'), json_pretty('1')",
        "SELECT json_pretty(NULL), json_pretty('x')",
        "SELECT json_pretty(json_object('a', json_array(1, 2), 'b', json('{}')))",
        "SELECT json_pretty('[1]', '  ', 3)",
        "SELECT json_pretty()",
    ]
    return stmts


def has_pretty():
    try:
        sqlite3.connect(":memory:").execute("SELECT json_pretty('1')")
        return True
    except sqlite3.Error:
        return False


def cli_version(cli):
    r = subprocess.run([cli, "-version"], capture_output=True, text=True)
    parts = r.stdout.split()[0].split(".") if r.returncode == 0 and r.stdout else []
    return tuple(int(p) for p in parts[:2]) if len(parts) >= 2 else (0, 0)


def run_cli(cli, stmts):
    """Runs single-row SELECTs of text or NULL in the sqlite3 tool, one process each: each
    column comes back as its type and its bytes in hex, and a failure prints to stderr."""
    out = []
    for sql in stmts:
        r = {"sql": sql, "params": None, "ordered": False}
        cols = [c.strip() for c in split_columns(sql[len("SELECT "):])]
        wrapped = "SELECT " + " || ',' || ".join(f"typeof({c}) || ':' || hex({c})" for c in cols)
        p = subprocess.run([cli, "-batch", ":memory:", wrapped], capture_output=True, encoding="utf-8")
        if p.returncode != 0 or p.stderr.strip():
            r["ok"] = False
            r["error"] = p.stderr.strip()
        else:
            row = []
            for cell in p.stdout.strip().split(","):
                kind, data = cell.split(":")
                row.append(None if kind == "null" else bytes.fromhex(data).decode("utf-8"))
                if kind not in ("null", "text"):
                    raise ValueError(f"{sql}: a {kind} column")
            r["ok"] = True
            r["columns"] = cols
            r["rows"] = [[json_tag(v) for v in row]]
            r["changes"] = 0
            r["lastInsertId"] = 0
        out.append(r)
    return out


def split_columns(body):
    """The result column texts of a SELECT list (commas outside parentheses and quotes)."""
    cols, depth, cur, quote = [], 0, "", None
    for c in body:
        if quote:
            cur += c
            if c == quote:
                quote = None
        elif c in "'\"":
            quote = c
            cur += c
        elif c == "(":
            depth += 1
            cur += c
        elif c == ")":
            depth -= 1
            cur += c
        elif c == "," and depth == 0:
            cols.append(cur)
            cur = ""
        else:
            cur += c
    cols.append(cur)
    return cols


def write(corpus, i, tables, res):
    corpus.append({"schema": i, "tables": tables, "results": res})
    write_luau(OUT, i, "json_edit_gen.py", tables, [(r["sql"], r["params"]) for r in res], escape=ESCAPE3)


def main():
    os.makedirs(OUT, exist_ok=True)
    for name in os.listdir(OUT):
        if name.startswith("corpus_") and name.endswith(".luau"):
            os.remove(os.path.join(OUT, name))
    corpus = []
    total = 0
    for i in range(SCHEMAS):
        tables, stmts = build(i)
        res = run(stmts, selects_only=True, tag=json_tag)
        total += len(res)
        write(corpus, i, tables, res)
    res = run(errpos_stmts(), selects_only=True, tag=json_tag)
    total += len(res)
    write(corpus, SCHEMAS, [], res)
    pretty = pretty_stmts()
    note = "json_pretty left out: this SQLite has none"
    if has_pretty():
        res = run([(s, None, False) for s in pretty], selects_only=True, tag=json_tag)
        note = "json_pretty by Python's SQLite"
    else:
        cli = shutil.which("sqlite3")
        res = None
        if cli and cli_version(cli) >= (3, 46):
            res = run_cli(cli, pretty)
            note = "json_pretty by " + subprocess.run([cli, "-version"], capture_output=True, text=True).stdout.split()[0] + " (sqlite3 tool)"
    if res:
        total += len(res)
        write(corpus, SCHEMAS + 1, [], res)
    errors = write_json(OUT, corpus)
    print(f"{len(corpus)} schemas, {total} statements ({errors} errors in SQLite), SQLite {sqlite3.sqlite_version}; {note}")


main()
