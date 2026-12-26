"""Diff the engine's corpus results against SQLite's.

usage: python -I compare.py <corpus.json> <results.json> [--show N] [--messages REGEX]
       [--first-line]

A statement matches when both succeed or both fail; for successes the column names, the
rows (as a multiset when the statement has no ORDER BY), changes and the last insert id
must be equal, and for a call of several statements, those of each statement. In a corpus with
events (trig_gen.py), so must the changes that a listener is told of. REALs compare with a
relative tolerance of 1e-12. Statements whose SQL matches an entry in EXCLUDE are counted apart,
as are those that failed only because the world doesn't load an optional mod they need. With --messages, a failure whose SQLite
message matches REGEX must also have the same message. With --first-line, only the first line
of ours has to be the same, and a message of ours that matches REGEX must be SQLite's too.
"""
import json
import math
import re
import sys

EXCLUDE = [
    # (reason, regex on the SQL)
]
NEEDS_MOD = re.compile(r"needs the [\w]+ mod")


def same_value(a, b):
    if a == b:
        return True
    if a[:1] == "r" and b[:1] == "r":
        x, y = float(a[1:]), float(b[1:])
        if math.isnan(x) and math.isnan(y):
            return True
        return abs(x - y) <= 1e-12 * max(1.0, abs(x), abs(y))
    return False


def same_rows(a, b, ordered):
    if len(a) != len(b):
        return False
    if not ordered:
        a, b = sorted(a), sorted(b)
        if all(len(x) == len(y) and all(same_value(p, q) for p, q in zip(x, y)) for x, y in zip(a, b)):
            return True
        return False
    return all(len(x) == len(y) and all(same_value(p, q) for p, q in zip(x, y)) for x, y in zip(a, b))


MESSAGES = re.compile(sys.argv[sys.argv.index("--messages") + 1]) if "--messages" in sys.argv else None
FIRST_LINE = "--first-line" in sys.argv


def diff(exp, got):
    d = diff_statement(exp, got)
    if d is None and got.get("mirror"):
        return f"the events don't give the rows of {got['mirror']}"
    if d is None and exp.get("events") is not None and not same_events(exp["events"], got.get("events")):
        return f"events\n    sqlite {exp['events'][:8]}\n    ours   {(got.get('events') or [])[:8]}"
    return d


def same_events(a, b):
    """Whether two lists of changes, [table, event, old row id, new row id, old values, new
    values], are the same, in the same order."""
    if b is None or len(a) != len(b):
        return False
    return all(x[:4] == y[:4] and all(same_rows([p or []], [q or []], True) for p, q in zip(x[4:], y[4:])) for x, y in zip(a, b))


def diff_statement(exp, got):
    if exp["ok"] != got["ok"]:
        return f"ok {exp['ok']} vs {got['ok']}: sqlite={exp.get('error')} ours={got.get('error')}"
    if not exp["ok"]:
        ours = got.get("error", "")
        line = ours.split("\n")[0] if FIRST_LINE else ours
        if MESSAGES and (MESSAGES.search(exp["error"]) or FIRST_LINE and MESSAGES.search(line)) and exp["error"] != line:
            return f"message: sqlite={exp['error']} ours={ours}"
        return None
    if "parts" in exp:
        # a call of several statements: each statement's result, in order
        got_parts = got.get("parts", [])
        if len(exp["parts"]) != len(got_parts):
            return f"statements {len(exp['parts'])} vs {len(got_parts)}"
        for n, (e, g) in enumerate(zip(exp["parts"], got_parts)):
            d = diff_result(e, g)
            if d:
                return f"statement {n + 1}: {d}"
    return diff_result(exp, got)


def diff_result(exp, got):
    if exp.get("columns") != got.get("columns") and (exp.get("columns") or got.get("columns")):
        return f"columns {exp.get('columns')} vs {got.get('columns')}"
    if "rows" in exp and not same_rows(exp["rows"], got.get("rows", []), exp["ordered"]):
        return f"rows\n    sqlite {exp['rows'][:6]}\n    ours   {got.get('rows', [])[:6]}"
    if exp["changes"] != got["changes"]:
        return f"changes {exp['changes']} vs {got['changes']}"
    if exp["lastInsertId"] != got["lastInsertId"]:
        return f"lastInsertId {exp['lastInsertId']} vs {got['lastInsertId']}"
    return None


def main():
    corpus = json.load(open(sys.argv[1], encoding="utf-8"))
    results = json.load(open(sys.argv[2], encoding="utf-8"))
    show = int(sys.argv[sys.argv.index("--show") + 1]) if "--show" in sys.argv else 15
    total = diffs = excluded = missing = skipped = 0
    shown = 0
    reasons = {}
    for s in corpus:
        got = results.get(str(s["schema"]))
        for i, exp in enumerate(s["results"]):
            total += 1
            if got is None or i >= len(got):
                missing += 1
                continue
            d = diff(exp, got[i])
            if d is None:
                continue
            if not got[i]["ok"] and NEEDS_MOD.search(got[i].get("error", "")):
                skipped += 1
                continue
            ex = next((r for r, pat in EXCLUDE if re.search(pat, exp["sql"])), None)
            if ex:
                excluded += 1
                reasons[ex] = reasons.get(ex, 0) + 1
                continue
            diffs += 1
            if shown < show:
                shown += 1
                print(f"[{s['schema']}:{i}] {exp['sql'][:220]}\n  params {exp['params']}\n  {d}")
    print(f"{total} statements: {diffs} differences, {excluded} excluded, {missing} missing")
    if skipped:
        print(f"  skipped {skipped}: they need an optional mod this world doesn't load")
    for r, n in reasons.items():
        print(f"  excluded {n}: {r}")
    sys.exit(1 if diffs or missing else 0)


main()
