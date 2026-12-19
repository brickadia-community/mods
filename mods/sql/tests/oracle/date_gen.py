"""SQLite oracle for sql's date and time functions: date, time, datetime, julianday,
unixepoch, strftime, timediff, and their modifiers, over fixed times (never 'now'), in a time
zone set for the run. Writes the same corpus format as gen.py, with the zone the engine's
database must use for 'localtime' and 'utc'.

usage: python -I date_gen.py <out dir> [seed] [TZ zone]

TZ is the C library's TZ text for SQLite's localtime() (such as XYZ-05:30 for UTC+05:30;
POSIX and the C library count the hours west of UTC), and zone the same offset as sql takes
it (+05:30). Without them both are UTC. Only fixed offsets compare: SQLite reads daylight
saving rules from the C library, and sql from lib_datetime's time zone table.
"""
import os
import random
import sys

OUT = sys.argv[1]
SEED = int(sys.argv[2]) if len(sys.argv) > 2 else 1
TZ = sys.argv[3] if len(sys.argv) > 3 else "UTC0"
ZONE = sys.argv[4] if len(sys.argv) > 4 else "UTC"
# the C library reads TZ when SQLite first asks for local time
os.environ["TZ"] = TZ
import sqlite3  # noqa: E402
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from corpus import chunks, lit, lua_str, q, run, write_json, write_luau  # noqa: E402

rng = random.Random(SEED)

TIMES = [
    "2024-06-01", "2024-06-01 13:04", "2024-06-01 13:04:05", "2024-06-01 13:04:05.678",
    "2024-06-01T13:04:05", "2024-06-01T13:04:05.1234567", "2024-02-29 23:59:59.999",
    "2023-02-29", "2023-02-31", "2024-04-31 12:00", "2024-01-31", "2023-12-31 23:59:59",
    "2000-01-01 00:00:00", "1970-01-01", "1969-12-31 23:59:59", "1900-03-01", "1600-02-29",
    "0000-01-01", "0001-01-01 00:00:00", "-0044-03-15 12:00", "-4713-11-24 12:00:00",
    "-4713-11-24 11:59:59", "9999-12-31 23:59:59", "9999-12-31 23:59:59.999",
    "2024-06-01 13:04:05+05:00", "2024-06-01 13:04:05-08:30", "2024-06-01 13:04Z",
    "2024-06-01 13:04:05.5z", "2024-06-01 13:04:05 +01:00", "2024-06-01T00:30:00-14:00",
    "2024-06-01 13:04:05+15:00", "2024-06-01 13:04:05+0500", "2024-06-01 24:00:00",
    "2024-06-01 23:60", "2024-06-01 13:04:60", "13:04", "13:04:05", "13:04:05.25",
    "24:00", "00:00:00.000", "13:04:05Z", "13:04+02:00", "2460462.5", "2460462", " 2460462.5 ",
    "0", "5373484.5", "5373484.499", "-1", "1e3", "2024-13-01", "2024-00-10", "2024-06-00",
    "2024-6-1", "24-06-01", "2024/06/01", " 2024-06-01", "2024-06-01 ", "2024-06-01  13:04",
    "2024-06-01TT13:04", "2024-06-01 1:04", "", "x", "nope", "today", "2024-06-01x",
    "+2024-06-01", "12024-06-01",
]
NUMS = [0, 1, -1, 2460462.5, 2460462, 1717247045, 1717247045.678, -86400, 5373484.5,
        5373484.4999, 2440587.5, 1e10, 253402300799, 253402300800, -210866760000,
        -210866760001, 0.5, 1721059.5]
MODS = [
    "+1 day", "-1 day", "+10 days", "+1.5 days", "-0.25 days", "+1 DAYS", "+2 Days",
    "1 day", "+1 hour", "-36 hours", "+90 minutes", "+1 minute", "+3600 seconds",
    "+0.5 seconds", "-1.25 second", "+1 month", "-1 month", "+13 months", "-14 months",
    "+1.5 months", "+1 year", "-1 year", "+1.5 years", "+400 years", "-10000 years",
    "+1 days ", "+1  days", "+1day", "+1 dayz", "+1 dayss", "+ 1 day", "+1e1 days",
    "+5", "5", "+01:30", "-01:30", "+12:00:00", "-00:00:01.5", "+24:00", "+25:00",
    "+1:30", "01:30", "+0001-02-03", "-0001-02-03", "+0000-11-30", "+0000-12-00",
    "+0000-00-31", "+0001-02-03 04:05", "-0001-00-00 12:00", "+0001-02-03 4:05",
    "+0001-02-03x", "+00001-02-03", "0001-02-03", "+0001-2-03", "start of month",
    "start of year", "start of day", "Start Of Month", "start of week", "start of  month",
    "weekday 0", "weekday 1", "weekday 6", "weekday 3.0", "weekday 7", "weekday 1.5",
    "weekday -1", "weekday  2", "Weekday 2", "weekday", "unixepoch", "julianday", "auto",
    "UnixEpoch", "localtime", "utc", "LOCALTIME", "UTC", "subsec", "subsecond", "SUBSEC",
    "", "x", "garbage", "now", "+NaN days", "+1e400 days", "+100000000 days",
    "+5373485 days", "-5373485 days", "+176546 months", "+14713 years",
]
FORMATS = [
    "%d", "%e", "%f", "%F", "%H", "%I", "%j", "%J", "%k", "%l", "%m", "%M", "%p", "%P",
    "%R", "%s", "%S", "%T", "%u", "%w", "%W", "%Y", "%%", "%Y-%m-%d %H:%M:%S",
    "day %j of %Y, week %W", "%a", "%G", "%V", "%", "x%", "100%%", "", "plain", "%%%d%%",
    "%Y%m%d%H%M%S", "%s.%f", "%l:%M %p",
]
FUNCS = ["date", "time", "datetime", "julianday", "unixepoch"]


def a_time():
    r = rng.random()
    if r < 0.75:
        return rng.choice(TIMES)
    if r < 0.9:
        return rng.choice(NUMS)
    # a random time in a common range
    y = rng.randint(1, 9999) if rng.random() < 0.3 else rng.randint(1950, 2100)
    s = f"{y:04d}-{rng.randint(1, 12):02d}-{rng.randint(1, 28):02d}"
    if rng.random() < 0.7:
        s += f" {rng.randint(0, 23):02d}:{rng.randint(0, 59):02d}"
        if rng.random() < 0.6:
            s += f":{rng.randint(0, 59):02d}"
            if rng.random() < 0.4:
                s += "." + str(rng.randint(0, 999)).zfill(3)
    return s


def a_mod():
    r = rng.random()
    if r < 0.7:
        return rng.choice(MODS)
    unit = rng.choice(["day", "days", "hour", "hours", "minute", "minutes", "second", "seconds", "month", "months", "year", "years"])
    n = rng.choice([rng.randint(-400, 400), round(rng.uniform(-50, 50), rng.randint(1, 3))])
    return f"{'+' if n >= 0 and rng.random() < 0.7 else ''}{n} {unit}"


def schema0():
    """Each function over every time value, without modifiers and with one."""
    stmts = []
    for f in FUNCS:
        for group in chunks(TIMES, 8):
            cols = ", ".join(f"{f}({q(t)}) AS c{j}" for j, t in enumerate(group))
            stmts.append((f"SELECT {cols}", None, False))
        for group in chunks(NUMS, 6):
            cols = ", ".join(f"{f}({lit(n)}) AS c{j}" for j, n in enumerate(group))
            stmts.append((f"SELECT {cols}", None, False))
        stmts.append((f"SELECT {f}(NULL), {f}('2024-06-01', NULL), {f}(TRUE), {f}(FALSE)", None, False))
    for group in chunks(TIMES, 8):
        cols = ", ".join(f"timediff({q(t)}, {q(rng.choice(TIMES))}) AS c{j}" for j, t in enumerate(group))
        stmts.append((f"SELECT {cols}", None, False))
    return stmts


def schema1():
    """The modifiers, one and several, on each function."""
    stmts = []
    for group in chunks(MODS, 6):
        for f in ["datetime", "julianday", "unixepoch"]:
            base = rng.choice(["2024-01-31 10:20:30.5", "2024-06-01 13:04:05", "2000-02-29", "1717247045", "2460462.25"])
            cols = ", ".join(f"{f}({q(base) if not base[0].isdigit() or '-' in base else base}, {q(m)}) AS c{j}" for j, m in enumerate(group))
            stmts.append((f"SELECT {cols}", None, False))
    for _ in range(160):
        f = rng.choice(FUNCS)
        t = a_time()
        mods = [a_mod() for _ in range(rng.choice([1, 1, 2, 2, 3, 4]))]
        args = ", ".join([lit(t)] + [q(m) for m in mods])
        stmts.append((f"SELECT {f}({args}) AS v, typeof({f}({args})) AS t", None, False))
    for _ in range(40):
        t = rng.choice(NUMS + [1717247045, 1e9, 1e12, -1e9, 2460462.5, "1717247045", "2460462.5"])
        m = rng.choice(["unixepoch", "julianday", "auto"])
        rest = [q(a_mod()) for _ in range(rng.randint(0, 2))]
        args = ", ".join([lit(t), q(m)] + rest)
        f = rng.choice(FUNCS)
        stmts.append((f"SELECT {f}({args})", None, False))
    stmts += [
        ("SELECT datetime('2024-06-01', 'unixepoch'), datetime(1717247045, 'start of day', 'unixepoch')", None, False),
        ("SELECT datetime(1717247045, 'unixepoch', 'unixepoch'), datetime(2460462.5, 'julianday', 'julianday')", None, False),
        ("SELECT datetime(1717247045.5, 'unixepoch', 'subsec'), unixepoch(1717247045.5, 'unixepoch', 'subsec')", None, False),
        ("SELECT unixepoch('2024-06-01 13:04:05.678', 'subsec'), unixepoch('2024-06-01 13:04:05.678')", None, False),
        ("SELECT time('13:04:05.678', 'subsec'), datetime('2024-06-01 13:04:59.9996', 'subsec'), time('23:59:59.9999', 'subsec')", None, False),
        ("SELECT datetime('2024-06-01', 'localtime'), datetime('2024-06-01', 'utc'), datetime('2024-06-01', 'localtime', 'utc')", None, False),
        ("SELECT datetime('2024-06-01', 'utc', 'localtime'), datetime('2024-06-01', 'localtime', 'localtime'), datetime('2024-06-01', 'utc', 'utc')", None, False),
        ("SELECT datetime('2024-06-01 12:00+02:00', 'localtime'), datetime('2024-06-01 12:00Z', 'utc'), datetime('2024-06-01 12:00Z', 'localtime')", None, False),
        ("SELECT datetime('1960-06-01 12:00', 'localtime'), datetime('2100-06-01 12:00', 'utc'), datetime('0005-06-01', 'localtime')", None, False),
        ("SELECT datetime(1717247045, 'unixepoch', 'localtime'), datetime(1717247045, 'auto', 'localtime', 'start of day', 'utc')", None, False),
        ("SELECT date('2024-01-31', '+1 month'), date('2024-03-31', '-1 month'), date('2024-02-29', '+1 year'), date('2024-02-29', '-4 years')", None, False),
        ("SELECT date('2024-06-15', 'start of month', '+1 month', '-1 day'), date('2024-06-15', 'weekday 0', '-7 days')", None, False),
        ("SELECT datetime('2024-06-01 13:04:05', 'start of day', '+12 hours', 'weekday 5', 'start of year')", None, False),
        ("SELECT julianday('2024-06-01') - julianday('2024-01-01'), unixepoch('2024-06-01') - unixepoch('1970-01-01')", None, False),
        ("SELECT date(), time(1, 2), datetime(julianday('2024-06-01'))", None, False),
        ("SELECT strftime('%Y'), strftime(), strftime(NULL, '2024-06-01'), strftime('%Y', NULL)", None, False),
        ("SELECT timediff('2024-06-01'), 1", None, False),
        ("SELECT timediff('2024-06-01', '2024-01-01', '2023-01-01')", None, False),
        ("SELECT timediff(NULL, '2024-01-01'), timediff('2024-01-01', NULL), timediff('x', '2024-01-01')", None, False),
        ("SELECT DATE('2024-06-01'), Time('13:04'), DateTime('2024-06-01'), JulianDay('2000-01-01'), UnixEpoch('1970-01-02'), StrFTime('%j', '2024-12-31')", None, False),
        ("SELECT date('2024-06-01', 5), date('2024-06-01', 1.5), date(20240601), date('2024-06-01', '+1 day', NULL)", None, False),
    ]
    return stmts


def schema2():
    """strftime over every specifier, and timediff over pairs."""
    stmts = []
    times = ["2024-06-01 13:04:05.678", "2024-12-31 23:59:59.9995", "2023-01-01 00:00:00",
             "2023-01-02", "2021-01-03 12:00", "0000-03-01", "-0044-03-15 06:07:08",
             "9999-12-31 23:59:59.999", "2024-06-01 00:30", "2024-06-01 12:00", "2024-06-01 12:59:60",
             "1717247045", "2460462.5"]
    for group in chunks(FORMATS, 6):
        for t in times:
            tv = t if t[0].isdigit() and "-" not in t else q(t)
            cols = ", ".join(f"strftime({q(fm)}, {tv}) AS c{j}" for j, fm in enumerate(group))
            stmts.append((f"SELECT {cols}", None, False))
    for _ in range(60):
        fm = "".join(rng.choice(FORMATS[:23] + ["-", " ", ":", "T", "x"]) for _ in range(rng.randint(1, 5)))
        t = a_time()
        mods = [q(a_mod()) for _ in range(rng.randint(0, 2))]
        stmts.append((f"SELECT strftime({', '.join([q(fm), lit(t)] + mods)})", None, False))
    for _ in range(50):
        a, b = a_time(), a_time()
        stmts.append((f"SELECT timediff({lit(a)}, {lit(b)}), timediff({lit(b)}, {lit(a)})", None, False))
    pairs = [
        ("2024-03-31", "2024-02-29"), ("2024-03-01", "2024-01-31"), ("2023-03-01", "2023-01-31"),
        ("2024-01-31 12:00", "2023-12-31 13:00"), ("2024-06-01 00:00:00.5", "2024-06-01"),
        ("2000-01-01", "1999-12-31 23:59:59.999"), ("9999-12-31 23:59:59", "0000-01-01"),
        ("-4713-11-24 12:00", "9999-12-31 23:59:59.999"), ("2024-02-29", "2023-02-28"),
        ("2024-06-01", "2024-06-01"), ("2024-05-31", "2024-02-29 12:00"),
    ]
    for a, b in pairs:
        stmts.append((f"SELECT timediff({q(a)}, {q(b)}), timediff({q(b)}, {q(a)}), "
                      f"datetime({q(b)}, timediff({q(a)}, {q(b)}))", None, False))
    return stmts


def schema3():
    """The functions over table columns and parameters: in result columns, WHERE, ORDER BY,
    GROUP BY, defaults, and changes."""
    stmts = [("CREATE TABLE ev (id INTEGER PRIMARY KEY, at TEXT, n INTEGER, r REAL, "
              "day TEXT DEFAULT (date('2024-01-01', '+1 month')), "
              "stamp INTEGER DEFAULT (unixepoch('2024-06-01 00:00'))) STRICT", None, False)]
    for _ in range(30):
        t = a_time()
        stmts.append(("INSERT INTO ev (at, n, r) VALUES (?, ?, ?)", [
            t if isinstance(t, str) else str(t),
            rng.choice([None, 0, 1717247045, -86400, 1, 2460462, 951782400]),
            rng.choice([None, 2460462.5, 1717247045.25, 0.5, -1.0, 2451544.5]),
        ], False))
    stmts.append(("INSERT INTO ev (at) VALUES ('2024-06-01') RETURNING day, stamp", None, False))
    for _ in range(70):
        f = rng.choice(FUNCS)
        col = rng.choice(["at", "n", "r"])
        kind = rng.randint(0, 7)
        m = q(a_mod())
        if kind == 0:
            stmts.append((f"SELECT id, {f}({col}) AS v FROM ev ORDER BY id", None, True))
        elif kind == 1:
            mod = rng.choice(["'unixepoch'", "'auto'", "'julianday'", m])
            stmts.append((f"SELECT id, {f}({col}, {mod}) AS v FROM ev ORDER BY id", None, True))
        elif kind == 2:
            stmts.append((f"SELECT id FROM ev WHERE {f}(at) > {f}('2000-01-01') ORDER BY id", None, True))
        elif kind == 3:
            stmts.append((f"SELECT id, {f}(at, {m}) AS v FROM ev ORDER BY v, id", None, True))
        elif kind == 4:
            stmts.append(("SELECT strftime('%Y', at) AS y, count(*) FROM ev GROUP BY y ORDER BY y", None, True))
        elif kind == 5:
            stmts.append((f"SELECT {f}(?1, ?2) AS v, typeof({f}(?1, ?2)) AS t",
                          [rng.choice([a_time(), 1717247045, 2460462.5, True, None]), a_mod()], False))
        elif kind == 6:
            stmts.append(("SELECT strftime(?1, ?2, ?3)", [rng.choice(FORMATS), a_time(), a_mod()], False))
        else:
            stmts.append((f"SELECT id, timediff(at, {lit(a_time())}) FROM ev ORDER BY id", None, True))
    stmts += [
        ("UPDATE ev SET at = datetime(at, '+1 day') WHERE date(at) IS NOT NULL RETURNING id, at", None, False),
        ("UPDATE ev SET n = unixepoch(at) WHERE at > '2000' RETURNING id, n", None, False),
        ("INSERT INTO ev (at, n) VALUES (date('2024-06-01', '+1 month'), unixepoch('2024-06-01')) RETURNING *", None, False),
        ("INSERT INTO ev (n) VALUES (julianday('2024-06-01'))", None, False),
        ("INSERT INTO ev (r) VALUES (julianday('2024-06-01')) RETURNING r", None, False),
        ("SELECT * FROM ev ORDER BY id", None, True),
        ("SELECT date(at) AS d, count(*) FROM ev GROUP BY d ORDER BY d", None, True),
        ("SELECT max(julianday(at)), min(datetime(at)), count(date(at)) FROM ev", None, False),
    ]
    return stmts


def main():
    os.makedirs(OUT, exist_ok=True)
    corpus = []
    total = 0
    for i, make in enumerate([schema0, schema1, schema2, schema3]):
        stmts = make()
        res = run(stmts)
        total += len(res)
        tables = ["ev"] if i == 3 else []
        corpus.append({"schema": i, "tables": tables, "results": res})
        write_luau(OUT, i, "date_gen.py", tables, stmts, f"\tzone = {lua_str(ZONE)},\n")
    errors = write_json(OUT, corpus)
    print(f"4 schemas, {total} statements ({errors} errors in SQLite), SQLite {sqlite3.sqlite_version}, zone {ZONE}")


main()
