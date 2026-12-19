"""SQLite oracle for sql's math functions: every one over NULL, integers (the largest and
smallest too), reals (signed zeros, huge, tiny), text that is wholly a number and text that
isn't, and booleans, as literals and as parameters; the two-argument ones over pairs; the
wrong numbers of arguments; and the functions over table columns, in WHERE, ORDER BY, and
aggregates. Writes the same corpus format as gen.py.

usage: python -I math_gen.py <out dir> [seed]
"""
import os
import random
import sqlite3
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from corpus import chunks, run, write_json, write_luau  # noqa: E402

OUT = sys.argv[1]
SEED = int(sys.argv[2]) if len(sys.argv) > 2 else 1
rng = random.Random(SEED)

ONE = ["ceil", "ceiling", "floor", "trunc", "ln", "log", "log2", "log10", "exp", "sqrt",
       "radians", "degrees", "acos", "asin", "atan", "cos", "sin", "tan", "acosh", "asinh",
       "atanh", "cosh", "sinh", "tanh"]
TWO = ["log", "pow", "power", "atan2", "mod"]

# (SQL literal, parameter value): a parameter of None leaves the literal out of the
# parameter runs
VALUES = [
    ("NULL", None), ("0", 0), ("1", 1), ("-1", -1), ("2", 2), ("3", 3), ("10", 10), ("-7", -7),
    ("100", 100), ("9223372036854775807", 9223372036854775807),
    ("-9223372036854775808", -9223372036854775808), ("4503599627370497", 4503599627370497),
    ("0.0", 0.0), ("-0.0", -0.0), ("0.5", 0.5), ("-0.5", -0.5), ("1.0", 1.0), ("-1.0", -1.0),
    ("1.5", 1.5), ("-2.5", -2.5), ("2.5", 2.5), ("3.7", 3.7), ("-3.7", -3.7), ("0.999", 0.999),
    ("1e-300", 1e-300), ("1e10", 1e10), ("-1e10", -1e10), ("1e300", 1e300), ("-1e300", -1e300),
    ("4503599627370496.5", 4503599627370496.5), ("1e20", 1e20), ("710.0", 710.0),
    ("'2'", "2"), ("'-3'", "-3"), ("' 4 '", " 4 "), ("'2.5'", "2.5"), ("'.5'", ".5"),
    ("'1.'", "1."), ("'1e2'", "1e2"), ("'-0'", "-0"), ("'x'", "x"), ("''", ""), ("'0x10'", "0x10"),
    ("'1e400'", "1e400"), ("'8x'", "8x"), ("'1e'", "1e"), ("' '", " "), ("'+5'", "+5"),
    ("TRUE", True), ("FALSE", False),
]
PAIR_VALUES = ["NULL", "0", "1", "2", "-2", "3", "10", "0.5", "-0.5", "2.5", "-8", "8.0",
               "'2'", "'x'", "'8x'", "1e300", "-0.0", "TRUE"]


def schema0():
    """Each one-argument function over every value, as literals and as parameters."""
    stmts = []
    for f in ONE:
        for group in chunks(VALUES, 8):
            cols = ", ".join(f"{f}({lit}) AS c{j}" for j, (lit, _) in enumerate(group))
            stmts.append((f"SELECT {cols}", None, False))
        params = [(lit, v) for lit, v in VALUES if lit != "NULL"]
        for group in chunks(params, 8):
            cols = ", ".join(f"{f}(?{j + 1}) AS c{j}" for j in range(len(group)))
            stmts.append((f"SELECT {cols}", [v for _, v in group], False))
        stmts.append((f"SELECT {f}(?1) AS c0, typeof({f}(?1)) AS c1", [None], False))
    return stmts


def schema1():
    """The two-argument functions over pairs, and pi."""
    stmts = []
    pairs = [(a, b) for a in PAIR_VALUES for b in PAIR_VALUES]
    for f in TWO:
        for group in chunks(pairs, 9):
            cols = ", ".join(f"{f}({a}, {b}) AS c{j}" for j, (a, b) in enumerate(group))
            stmts.append((f"SELECT {cols}", None, False))
    for _ in range(30):
        f = rng.choice(TWO)
        a = rng.choice([rng.randint(-20, 20), round(rng.uniform(-20, 20), 3), str(rng.randint(-5, 9))])
        b = rng.choice([rng.randint(-20, 20), round(rng.uniform(-20, 20), 3), None])
        stmts.append((f"SELECT {f}(?1, ?2) AS v, typeof({f}(?1, ?2)) AS t", [a, b], False))
    stmts += [
        ("SELECT pi() AS p, typeof(pi()) AS t, radians(180) = pi() AS r, degrees(pi()) AS d", None, False),
        ("SELECT round(sin(pi() / 6), 12), round(cos(pi() / 3), 12), round(tan(pi() / 4), 12)", None, False),
        ("SELECT exp(ln(5)), log(100), log(2, 8), log10(1000), log2(1024)", None, False),
        ("SELECT pow(2, 10), power(2, -1), pow(-8, 1.0 / 3), pow(0, 0), pow(0, -1), pow(-1, 0.5)", None, False),
        ("SELECT mod(7, 3), mod(-7, 3), mod(7, -3), mod(7.5, 2), mod(5, 0), mod(5, 0.0), mod(0, 5)", None, False),
        ("SELECT atan2(1, 1), atan2(-1, -1), atan2(0, -1), atan2(0, 0), atan2(-0.0, -1)", None, False),
        ("SELECT ceil(-0.5), floor(-0.0), trunc(-0.5), trunc(2.9), ceil(9223372036854775807)", None, False),
        ("SELECT sqrt(16), sqrt(2), sqrt(-1), sqrt(-0.0), sqrt('9')", None, False),
        ("SELECT acosh(1), asinh(0), atanh(0), atanh(1), atanh(-1), atanh(2), acosh(0.5)", None, False),
        ("SELECT cosh(0), sinh(0), tanh(0), cosh(1000), sinh(-1000), tanh(1000), tanh(-1000)", None, False),
        ("SELECT asinh(1e300), asinh(-1e300), acosh(1e300), asinh(1e-10), atanh(1e-10)", None, False),
        ("SELECT log(1, 10), log(0, 10), log(-2, 8), log(0.5, 8), log('x', 8), log(2, NULL), log(NULL, 2)", None, False),
        ("SELECT log(2, 'x'), log(2, '8x'), log(2, 0), log(2, -1), log(10, 1e300)", None, False),
        ("SELECT ceil(), 1", None, False),
        ("SELECT pi(1)", None, False),
        ("SELECT log(1, 2, 3)", None, False),
        ("SELECT pow(2)", None, False),
        ("SELECT mod(1, 2, 3)", None, False),
        ("SELECT atan2(1)", None, False),
        ("SELECT sqrt(1, 2)", None, False),
        ("SELECT CEIL(1.5), Floor(-1.5), POWER(3, 2), Pi()", None, False),
    ]
    return stmts


def schema2():
    """The functions over a table's columns: in result columns, WHERE, ORDER BY, GROUP BY,
    and aggregates."""
    stmts = [("CREATE TABLE m (id INTEGER PRIMARY KEY, a INTEGER, b TEXT, c REAL) STRICT", None, False)]
    texts = [None, "1", "2.5", "x", " 3", "-4", "1e3", ""]
    for _ in range(24):
        stmts.append(("INSERT INTO m (a, b, c) VALUES (?, ?, ?)", [
            rng.choice([None, -5, -2, -1, 0, 1, 2, 3, 7, 12, 100]),
            rng.choice(texts),
            rng.choice([None, -2.5, -1.0, -0.5, 0.0, 0.25, 0.5, 1.0, 1.5, 2.0, 3.75, 10.0]),
        ], False))
    one = [f for f in ONE]
    for _ in range(60):
        f = rng.choice(one)
        g = rng.choice(TWO)
        col = rng.choice(["a", "b", "c", "id"])
        col2 = rng.choice(["a", "c", "id", "2", "0.5"])
        kind = rng.randint(0, 6)
        if kind == 0:
            stmts.append((f"SELECT id, {f}({col}) AS v FROM m ORDER BY id", None, True))
        elif kind == 1:
            stmts.append((f"SELECT id, {g}({col}, {col2}) AS v FROM m ORDER BY id", None, True))
        elif kind == 2:
            stmts.append((f"SELECT id FROM m WHERE {f}({col}) > {rng.choice([0, 0.5, 1, 2])} ORDER BY id", None, True))
        elif kind == 3:
            stmts.append((f"SELECT id, {f}({col}) AS v FROM m ORDER BY v, id", None, True))
        elif kind == 4:
            stmts.append((f"SELECT round(sum({f}({col})), 9), count({f}({col})), round(max({g}({col}, {col2})), 9) FROM m", None, False))
        elif kind == 5:
            stmts.append((f"SELECT {rng.choice(['ceil', 'floor', 'trunc'])}({rng.choice(['c', 'a', 'b'])}) AS k, count(*) FROM m GROUP BY k ORDER BY k", None, True))
        else:
            stmts.append((f"SELECT id, typeof({f}({col})) AS t, typeof({g}({col}, {col2})) AS t2 FROM m ORDER BY id", None, True))
    stmts += [
        ("SELECT id, mod(a, 3), mod(id, 2) FROM m WHERE mod(id, 2) = 0 ORDER BY id", None, True),
        ("SELECT a, floor(a / 2.0), ceil(c), trunc(c) FROM m ORDER BY id", None, True),
        ("UPDATE m SET c = sqrt(abs(c)) WHERE c IS NOT NULL RETURNING id, c", None, False),
        ("UPDATE m SET a = ceil(c) WHERE c IS NOT NULL RETURNING id, a", None, False),
        ("UPDATE m SET a = pow(2, 70) WHERE id = 1", None, False),
        ("INSERT INTO m (a, c) VALUES (floor(7.9), log2(8)) RETURNING *", None, False),
        ("SELECT * FROM m ORDER BY id", None, True),
    ]
    return stmts


def main():
    os.makedirs(OUT, exist_ok=True)
    corpus = []
    total = 0
    for i, make in enumerate([schema0, schema1, schema2]):
        stmts = make()
        res = run(stmts)
        total += len(res)
        tables = ["m"] if i == 2 else []
        corpus.append({"schema": i, "tables": tables, "results": res})
        write_luau(OUT, i, "math_gen.py", tables, stmts)
    errors = write_json(OUT, corpus)
    print(f"3 schemas, {total} statements ({errors} errors in SQLite), SQLite {sqlite3.sqlite_version}")


main()
