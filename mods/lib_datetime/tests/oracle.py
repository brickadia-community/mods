"""Writes lib_datetime's oracle cases: inputs with the answers Python gives, in batch files that
tests/oracle_run.luau checks in game. Needs Python 3.11+ with the pinned packages from
tests/fetch.mjs installed in a venv (tzdata 2026.6, croniter 8.0.0, python-dateutil 4.0.0);
run it with that venv's python and -I.

usage: python -I oracle.py <kind> <out dir> [count] [seed]
kinds:
  zones  random instants and wall times in every zone, a third near transitions
  add    calendar month and day arithmetic in zones with daylight saving time
  iso    ISO 8601 text: the hand-written core set, then generated strings
  cron   cron expressions x start times x zones, against croniter
  cron6  the same with a seconds field first (croniter's second_at_beginning), some with a
         seventh (year) field, which lib_datetime refuses

Each case is one line of tab-separated fields: kind, zone, input, expected ("ERR" when
Python refuses it). Text fields are percent-encoded. Every batch holds at most 5,000 cases.
"""
import os
import random
import sys
import urllib.parse
from datetime import datetime, timedelta, timezone
from zoneinfo import ZoneInfo, available_timezones

import tzdata

assert tzdata.IANA_VERSION == "2026f", tzdata.IANA_VERSION
import zoneinfo

assert zoneinfo.TZPATH == () or os.name == "nt", "zoneinfo must read the tzdata package"

UTC = timezone.utc
EPOCH = datetime(1970, 1, 1, tzinfo=UTC)
ZONES = sorted(available_timezones())
BATCH = 5000
HERE = os.path.dirname(os.path.abspath(__file__))


def enc(s: str) -> str:
    return urllib.parse.quote(s, safe="")


def at(t: int, z):
    return (EPOCH + timedelta(seconds=t)).astimezone(z)


def ts(dt) -> int:
    v = dt.timestamp()
    assert v == int(v)
    return int(v)


def utc_year_start(y: int) -> int:
    return ts(datetime(y, 1, 1, tzinfo=UTC))


def offset_at(t: int, z) -> int:
    return int(at(t, z).utcoffset().total_seconds())


def transitions_in(z, y: int):
    """Offset changes in year y (UTC), found by bisection between month starts."""
    pts = [utc_year_start(y)] + [ts(datetime(y, m, 1, tzinfo=UTC)) for m in range(2, 13)] + [utc_year_start(y + 1)]
    out = []
    for a, b in zip(pts, pts[1:]):
        oa, ob = offset_at(a, z), offset_at(b, z)
        if oa == ob:
            continue
        while b - a > 1:
            m = (a + b) // 2
            if offset_at(m, z) == oa:
                a = m
            else:
                b = m
        out.append((b, oa, offset_at(b, z)))
    return out


def instant_expected(t: int, name: str):
    z = ZoneInfo(name)
    try:
        dt = at(t, z)
    except (OverflowError, ValueError):
        return "ERR"
    off = int(dt.utcoffset().total_seconds())
    iso = dt.isoformat()
    if name in ("UTC", "Etc/UTC"):
        iso = iso.replace("+00:00", "Z")
    return ",".join(
        str(v)
        for v in (
            dt.year, dt.month, dt.day, dt.hour, dt.minute, dt.second, dt.fold,
            dt.isoweekday() % 7, dt.timetuple().tm_yday, off, int(bool(dt.dst())), enc(dt.tzname()), enc(iso),
        )
    )


def wall_expected(w, fold: int, name: str):
    try:
        dt = datetime(*w, fold=fold, tzinfo=ZoneInfo(name))
        return str(ts(dt))
    except (OverflowError, ValueError):
        return "ERR"


def gen_zones(rng: random.Random, count: int):
    lo, hi = utc_year_start(1800), utc_year_start(2200)
    cases = []
    while len(cases) < count:
        name = rng.choice(ZONES)
        z = ZoneInfo(name)
        r = rng.random()
        kind = "i" if rng.random() < 0.55 else "w"
        near = None
        if r < 0.4:
            y = rng.choice([rng.randint(1850, 2150), rng.randint(1960, 2060), rng.randint(2030, 2400)])
            tr = transitions_in(z, y)
            if tr:
                near = rng.choice(tr)
        if kind == "i":
            if near:
                t = near[0] + rng.choice([0, -1, 1, rng.randint(-86400, 86400), rng.randint(-7200, 7200)])
            elif r < 0.45:
                t = rng.choice([rng.randint(-62135596800, -62135596800 + 200000), rng.randint(253402300799 - 200000, 253402300799)])
            elif r < 0.55:
                t = rng.randint(-62135596800, 253402300799)
            else:
                t = rng.randint(lo, hi)
            cases.append(f"i\t{enc(name)}\t{t}\t{instant_expected(t, name)}")
        else:
            if near:
                tt, o1, o2 = near
                span = abs(o2 - o1) + 3600
                base = tt + o1
                wsec = base + rng.choice([rng.randint(-span, span), (rng.randint(-span, span) // 60) * 60, 0, o2 - o1, -1])
                d = EPOCH.replace(tzinfo=None) + timedelta(seconds=wsec)
            else:
                d = datetime(rng.randint(2, 9998), 1, 1) + timedelta(seconds=rng.randint(0, 365 * 86400 - 1))
                if r < 0.9:
                    d = datetime(rng.randint(1800, 2200), 1, 1) + timedelta(seconds=rng.randint(0, 365 * 86400 - 1))
            if not 2 <= d.year <= 9998:
                continue
            w = (d.year, d.month, d.day, d.hour, d.minute, d.second)
            fold = rng.randint(0, 1)
            cases.append(f"w\t{enc(name)}\t{','.join(map(str, w))},{fold}\t{wall_expected(w, fold, name)}")
    return cases


def days_in(y, m):
    return [31, 29 if y % 4 == 0 and (y % 100 != 0 or y % 400 == 0) else 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][m - 1]


def add_expected(t: int, months: int, days: int, name: str):
    z = ZoneInfo(name)
    if months == 0 and days == 0:
        return str(t)  # nothing to add: the instant stays, even in the second pass of a fold
    try:
        p = at(t, z)
        mm = p.month - 1 + months
        y, m = p.year + mm // 12, mm % 12 + 1
        d = min(p.day, days_in(y, m))
        nd = datetime(y, m, d) + timedelta(days=days)
        r = datetime(nd.year, nd.month, nd.day, p.hour, p.minute, p.second, fold=0, tzinfo=z)
        return str(ts(r))
    except (OverflowError, ValueError):
        return "ERR"


def gen_add(rng: random.Random, count: int):
    dst_zones = [n for n in ZONES if transitions_in(ZoneInfo(n), 2026)]
    cases = []
    for _ in range(count):
        name = rng.choice(dst_zones) if rng.random() < 0.85 else rng.choice(ZONES)
        z = ZoneInfo(name)
        if rng.random() < 0.5:
            tr = transitions_in(z, rng.randint(1970, 2100))
            t = (rng.choice(tr)[0] if tr else utc_year_start(2000)) + rng.randint(-90000, 90000)
        else:
            t = rng.randint(utc_year_start(1900), utc_year_start(2150))
        if rng.random() < 0.3:
            # land on month ends
            p = at(t, z)
            t += (days_in(p.year, p.month) - p.day) * 86400
        months = rng.choice([0, rng.randint(-30, 30), rng.randint(-1200, 1200), 1, -1, 12])
        days = rng.choice([0, rng.randint(-400, 400), rng.randint(-100000, 100000), 1, -1, 7])
        cases.append(f"a\t{enc(name)}\t{t},{months},{days}\t{add_expected(t, months, days, name)}")
    return cases


# ISO 8601 ---------------------------------------------------------------------------------

import re

# The strict profile lib_datetime accepts; strings Python also takes outside it are counted
# per category instead of being differences.
D_EXT = r"\d{4}-\d{2}-\d{2}|\d{4}-W\d{2}(?:-\d)?"
D_BAS = r"\d{4}\d{2}\d{2}|\d{4}W\d{2}\d?"
T_EXT = r"\d{2}(?::\d{2}(?::\d{2}(?:[.,]\d{1,9})?)?)?"
T_BAS = r"\d{2}(?:\d{2}(?:\d{2}(?:[.,]\d{1,9})?)?)?"
OFF = r"(?:Z|[+-]\d{2}(?::?\d{2})?)"
PROFILE = re.compile(rf"(?:(?:{D_EXT})(?:[Tt ](?:{T_EXT}){OFF}?)?|(?:{D_BAS})(?:[Tt ](?:{T_BAS}){OFF}?)?)", re.ASCII)

CATEGORIES = [
    ("separator other than T, t or space", re.compile(r"^\d{4}-?(?:\d{2}-?\d{2}|W\d{2}-?\d?)[^Tt \d].*", re.ASCII)),
    ("basic and extended forms mixed", re.compile(r"^(?:\d{4}-\d{2}-\d{2}|\d{4}-W\d{2}(?:-\d)?)[Tt ]\d{4}|^(?:\d{8}|\d{4}W\d{2,3})[Tt ]\d{2}:", re.ASCII)),
    ("offset with seconds or fraction", re.compile(r"[+-]\d{2}:?\d{2}:?\d{2}", re.ASCII)),
    ("fraction without seconds or digits", re.compile(r"[Tt ]\d{2}(?::?\d{2})?[.,]|[.,](?:Z|[+-]|$)", re.ASCII)),
    ("more than 9 fraction digits", re.compile(r"[.,]\d{10,}", re.ASCII)),
    ("space before the offset", re.compile(r"\d \s*[-+Z]|\d\s+$", re.ASCII)),
    ("odd digit count in a basic time", re.compile(r"[Tt ]\d(?:\d\d)*(?:[-+Z]|$)", re.ASCII)),
    ("outside years 1 to 9999 in UTC", re.compile(r"^(?:0001|9999)", re.ASCII)),
]

CORE = [
    "2026-12-15", "20261215", "2026-12-15T09:30", "2026-12-15T09:30:15Z", "2026-12-15T09:30:15.25+05:30",
    "2026-12-15 09:30:15-08:00", "20261215T093015Z", "20261215T0930", "2026-W51-2", "2026W512", "2026-W51",
    "2026-12-15T09", "2026-12-15t09:30", "2026-12-15T09:30:15,5Z", "2026-12-15T09:30:15.123456789Z",
    "2026-12-15T09:30:15+0530", "2026-12-15T09:30:15+05", "2026-12-15T09:30-00:00", "2020-W53-7",
    "2024-02-29", "2000-02-29T23:59:59Z", "1970-01-01T00:00:00Z", "0001-01-01T00:00:00Z", "9999-12-31T23:59:59Z",
    # rejected
    "2026-12-15T24:00", "2026-13-01", "2026-02-29", "2026-12-32", "2026-12-15T09:60", "2026-12-15T09:30:60",
    "2026-W54-1", "2026-W53-1", "2026-W51-8", "2026-W00-1", "0000-01-01", "2026-1-15", "2026-12-5", "26-12-15",
    "2026-12-15T9:30", "2026-12-15T", "2026-12-15T09:30:15.Z", "2026-12-15T09:30z", "2026-12-15T09:30+24:00",
    "2026-12-15T09:30+05:3", "2026-12-15T09:30+5:30", "+2026-12-15", "2026-12-15T09:30:15.1234567890Z",
    "2026-001", "2026-12", "2026", "", " 2026-12-15", "2026-12-15 ", "2026-12-15T09:30Z ", "2026-12-15x09:30",
    "2026-12-15T0930", "20261215T09:30", "2026-12-15T09:30:15+05:30:15", "2026-12-15T09:30 +05:30",
    "2026-12-15T09:30.5", "2026-12-15T09.5", "２０２６-12-15", "2026-12-15T09:30:15ZZ", "2026-12-15TZ",
]


def iso_expected(s: str, zone: str):
    try:
        dt = datetime.fromisoformat(s)
    except (ValueError, OverflowError):
        return "ERR"
    if dt.tzinfo is None:
        try:
            dt = dt.replace(tzinfo=ZoneInfo(zone), fold=0)
        except (ValueError, OverflowError):
            return "ERR"
    off = int(dt.utcoffset().total_seconds())
    whole = (dt.replace(microsecond=0) - EPOCH) // timedelta(seconds=1)
    return f"{whole},{dt.microsecond},{off}"


def gen_iso_string(rng: random.Random) -> str:
    clean = rng.random() < 0.7
    ext = rng.random() < 0.6
    y = rng.choice([rng.randint(1, 9999), rng.randint(1900, 2100), rng.randint(1900, 2100), 1, 9999, 2020, 2026])
    if rng.random() < 0.72:
        m = rng.randint(1, 12) if clean else rng.choice([rng.randint(1, 12), 0, 13, 2])
        d = rng.randint(1, days_in(y, m)) if clean else rng.choice([rng.randint(1, 31), 0, 29, 30, 31, 32])
        date = f"{y:04d}-{m:02d}-{d:02d}" if ext else f"{y:04d}{m:02d}{d:02d}"
    else:
        w = rng.randint(1, 52) if clean else rng.choice([rng.randint(1, 53), 0, 53, 54, 52])
        wd = rng.choice(["", str(rng.randint(1, 7))]) if clean else rng.choice(["", str(rng.randint(0, 8))])
        date = f"{y:04d}-W{w:02d}" + (f"-{wd}" if wd else "") if ext else f"{y:04d}W{w:02d}{wd}"
    if rng.random() < 0.12:
        return date
    sep = rng.choice(["T", "T", "T", " ", "t"]) if clean else rng.choice(["T", " ", "t", "x", "_"])
    if clean:
        h, mi, s = rng.randint(0, 23), rng.randint(0, 59), rng.randint(0, 59)
    else:
        h, mi, s = rng.choice([rng.randint(0, 23), 24]), rng.choice([rng.randint(0, 59), 60]), rng.choice([rng.randint(0, 59), 60])
    tx = ext if (clean or rng.random() < 0.8) else not ext
    c = ":" if tx else ""
    parts = rng.randint(1, 4)
    time = f"{h:02d}"
    if parts >= 2:
        time += f"{c}{mi:02d}"
    if parts >= 3:
        time += f"{c}{s:02d}"
    if parts >= 4:
        n = rng.choice([1, 2, 3, 6, 9]) if clean else rng.choice([1, 3, 6, 9, rng.randint(1, 12), 0])
        time += rng.choice([".", ".", ","]) + "".join(str(rng.randint(0, 9)) for _ in range(n))
    if clean:
        oh, om = rng.randint(0, 23), rng.choice([0, 30, 45, rng.randint(0, 59)])
        off = rng.choice(["", "", "Z", f"{rng.choice('+-')}{oh:02d}" + rng.choice([f":{om:02d}", f"{om:02d}", ""])])
    else:
        off = rng.choice(["", "Z", "z", "+05:30", "-08:00", "+0000", "-00:00", "+09", "+23:59", "+24:00", "-12:45", "+05:30:15", " +01:00", "+5:30"])
    out = date + sep + time + off
    if not clean and rng.random() < 0.15:
        i = rng.randrange(len(out) + 1)
        out = out[:i] + rng.choice("-:.T Z9W+") + out[i:]
    if not clean and rng.random() < 0.1 and out:
        i = rng.randrange(len(out))
        out = out[:i] + out[i + 1 :]
    return out


def gen_iso(rng: random.Random, count: int):
    zones = ["UTC", "America/New_York", "Europe/London", "Australia/Lord_Howe", "Asia/Kolkata", "Pacific/Chatham"]
    cases = []
    strings = [(s, "UTC") for s in CORE] + [(s, "America/New_York") for s in CORE]
    while len(strings) < count:
        strings.append((gen_iso_string(rng), rng.choice(zones)))
    for s, z in strings:
        exp = iso_expected(s, z)
        ours = PROFILE.fullmatch(s) is not None
        if exp != "ERR" and not ours:
            cat = next((n for n, rx in CATEGORIES if rx.search(s)), None)
            if cat is None:
                raise SystemExit(f"Python accepts {s!r} outside the profile with no category")
            exp = "ERR"  # we refuse these; the runner counts them as refusals
            cases.append(f"p\t{enc(z)}\t{enc(s)}\t{exp}\t{enc(cat)}")
            continue
        if exp != "ERR" and ours:
            whole = int(exp.split(",")[0])
            if not -62135596800 <= whole <= 253402300799:
                cases.append(f"p\t{enc(z)}\t{enc(s)}\tERR\t{enc('outside years 1 to 9999 in UTC')}")
                continue
        cases.append(f"p\t{enc(z)}\t{enc(s)}\t{exp}")
    return cases


# cron -------------------------------------------------------------------------------------

from croniter import croniter, CroniterError

CRON_ZONES = [
    "UTC", "America/New_York", "Europe/London", "Europe/Dublin", "Australia/Lord_Howe", "Pacific/Chatham",
    "Antarctica/Troll", "America/Santiago", "Asia/Tehran", "Africa/Casablanca", "Pacific/Apia", "Asia/Kolkata",
    "America/St_Johns", "Australia/Sydney", "Europe/Berlin", "America/Havana", "Asia/Gaza",
]

MONTHS = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
DOWS = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]


def cron_field(rng: random.Random, idx: int) -> str:
    lo, hi = [(0, 59), (0, 23), (1, 31), (1, 12), (0, 7)][idx]

    def val():
        if idx == 3 and rng.random() < 0.3:
            n = rng.choice(MONTHS)
            return n.upper() if rng.random() < 0.3 else n
        if idx == 4 and rng.random() < 0.3:
            n = rng.choice(DOWS)
            return n.upper() if rng.random() < 0.3 else n.title()
        return str(rng.randint(lo, hi))

    r = rng.random()
    if r < 0.3:
        return "*"
    if r < 0.4:
        return f"*/{rng.choice([1, 2, 3, 5, 7, 10, 15, 30, rng.randint(1, 70)])}"
    if r < 0.55:
        return val()
    if r < 0.68:
        a, b = val(), val()
        return f"{a}-{b}" + (f"/{rng.randint(1, 12)}" if rng.random() < 0.3 else "")
    if r < 0.75:
        return f"{val()}/{rng.randint(1, 20)}"
    if r < 0.85:
        return ",".join(rng.choice([val(), f"{val()}-{val()}"]) for _ in range(rng.randint(2, 4)))
    if idx == 2:
        return rng.choice(["L", "l", f"{rng.randint(1, 31)}W", f"W{rng.randint(1, 31)}", "?", f"{rng.randint(1, 31)}-L", "L,15", "LW", "32", "0"])
    if idx == 4:
        return rng.choice([f"{rng.randint(0, 7)}#{rng.randint(1, 5)}", f"{rng.choice(DOWS)}#{rng.randint(1, 6)}", f"L{rng.randint(0, 6)}", "?", f"1-5#{rng.randint(1, 5)}", f"5,5#2", "8", "mon-fri"])
    return rng.choice([val(), "*/0", f"{hi + 1}", "-1", "a", f"{val()},{val()}"])


def gen_cron_expr(rng: random.Random) -> str:
    if rng.random() < 0.03:
        return rng.choice(["@hourly", "@daily", "@weekly", "@monthly", "@yearly", "@annually", "@midnight", "@HOURLY", "* * * *", "* * * * * * * *", "", "0  9 * *   1"])
    return " ".join(cron_field(rng, i) for i in range(5))


def cron_expected(expr: str, start: int, zone: str, **options):
    try:
        it = croniter(expr, at(start, ZoneInfo(zone)), **options)
        v = it.get_next(float)
    except CroniterError:
        return "ERR"
    except (ValueError, KeyError, TypeError, IndexError, OverflowError):
        return "ERR"
    assert v == int(v), (expr, start, zone, v)
    return str(int(v))


def gen_cron(rng: random.Random, count: int):
    cases = []
    while len(cases) < count:
        expr = gen_cron_expr(rng)
        zone = rng.choice(CRON_ZONES) if rng.random() < 0.8 else rng.choice(ZONES)
        z = ZoneInfo(zone)
        r = rng.random()
        if r < 0.5:
            tr = transitions_in(z, rng.randint(1970, 2100))
            start = (rng.choice(tr)[0] if tr else utc_year_start(2026)) + rng.randint(-10800, 10800)
        else:
            start = rng.randint(utc_year_start(1970), utc_year_start(2100))
        if rng.random() < 0.3:
            start = start // 60 * 60
        cases.append(f"c\t{enc(zone)}\t{enc(expr)}\t{start}\t{cron_expected(expr, start, zone)}")
    return cases


def gen_cron6_expr(rng: random.Random) -> str:
    r = rng.random()
    if r < 0.03:
        return rng.choice([
            "*/10 * * * * *", "0 * * * * *", "* * * * * *", "@hourly", "@daily", "30 0 9 * * MON",
            "0  0 9 * *   1", "* * * * * * *", "0 0 9 * * MON 2027", "* * * * * * * *", "*/0 * * * * *",
        ])
    if r < 0.06:
        # seven fields: lib_datetime has no year field and refuses them
        return " ".join(cron_field(rng, i % 5) for i in range(6)) + " " + rng.choice(["*", "2027", "2026-2030"])
    second = cron_field(rng, 0)
    return second + " " + " ".join(cron_field(rng, i) for i in range(5))


def gen_cron6(rng: random.Random, count: int):
    cases = []
    while len(cases) < count:
        expr = gen_cron6_expr(rng)
        zone = rng.choice(CRON_ZONES) if rng.random() < 0.8 else rng.choice(ZONES)
        z = ZoneInfo(zone)
        r = rng.random()
        if r < 0.6:
            tr = transitions_in(z, rng.randint(1970, 2100))
            near = rng.randint(-10800, 10800) if rng.random() < 0.6 else rng.choice([-1, -2, -30, -61, 0, 1, rng.randint(-120, 120)])
            start = (rng.choice(tr)[0] if tr else utc_year_start(2026)) + near
        else:
            start = rng.randint(utc_year_start(1970), utc_year_start(2100))
        if rng.random() < 0.2:
            start = start // 60 * 60
        if len(expr.split()) == 7:
            cases.append(f"c\t{enc(zone)}\t{enc(expr)}\t{start}\tERR\t{enc('seven fields (a year)')}")
            continue
        cases.append(f"c\t{enc(zone)}\t{enc(expr)}\t{start}\t{cron_expected(expr, start, zone, second_at_beginning=True)}")
    return cases


def main():
    kind, out = sys.argv[1], sys.argv[2]
    count = int(sys.argv[3]) if len(sys.argv) > 3 else {"zones": 110000, "add": 20000, "iso": 20000, "cron": 30000, "cron6": 10000}[kind]
    seed = int(sys.argv[4]) if len(sys.argv) > 4 else 20261215
    rng = random.Random(f"{kind}:{seed}")
    cases = {"zones": gen_zones, "add": gen_add, "iso": gen_iso, "cron": gen_cron, "cron6": gen_cron6}[kind](rng, count)
    os.makedirs(out, exist_ok=True)
    for i in range(0, len(cases), BATCH):
        with open(os.path.join(out, f"{kind}_{i // BATCH:03d}.txt"), "w", encoding="utf-8", newline="\n") as f:
            f.write("\n".join(cases[i : i + BATCH]) + "\n")
    errs = sum(1 for c in cases if c.split("\t")[-1] == "ERR" or "\tERR\t" in c)
    print(f"{kind}: {len(cases)} cases ({errs} refused by Python) in {(len(cases) + BATCH - 1) // BATCH} batches")


main()
