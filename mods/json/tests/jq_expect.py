"""Asks jq for the answer to every case in <out dir>/cases.json; writes expected.json.

    python -I mods/json/tests/jq_expect.py <out dir>

Needs the jq Python package (pip install jq: it bundles jq 1.8). Each answer is a list:
every output as jq's tojson text, then "\\u0001ERR" + the error value's tojson if the filter
failed, or ["\\u0001COMPILE"] if jq refused the filter. Numbers in the filter, the input and
the outputs pass through `* 1`, so jq's kept source text (1.000, 1E2) reads and prints the
way the double does. A case that takes more than 5 seconds gets null.
"""
import json
import re
import subprocess
import sys
import threading

NAME = re.compile(r"[$@.]?[A-Za-z_][A-Za-z0-9_]*")
NUMBER = re.compile(r"(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?")


def double_literals(prog):
    """prog with each number literal as (n * 1): json numbers are doubles, and jq keeps
    a literal's source text (and makes -0 of a literal 0 read as 0)."""
    out, i, n = [], 0, len(prog)
    in_string, depth, outer = False, 0, []
    while i < n:
        c = prog[i]
        if in_string:
            if c == "\\" and prog[i + 1 : i + 2] == "(":
                out.append("\\(")
                i += 2
                outer.append(depth)
                depth, in_string = 0, False
            elif c == "\\":
                out.append(prog[i : i + 2])
                i += 2
            else:
                in_string = c != '"'
                out.append(c)
                i += 1
            continue
        if c == '"':
            in_string = True
        elif c == "(":
            depth += 1
        elif c == ")":
            if depth == 0 and outer:
                depth, in_string = outer.pop(), True
                out.append(c)
                i += 1
                continue
            depth -= 1
        m = NAME.match(prog, i)
        if m:
            out.append(m.group())
            i = m.end()
            continue
        m = NUMBER.match(prog, i)
        if m:
            out.append("(" + m.group() + " * 1)")
            i = m.end()
            continue
        out.append(c)
        i += 1
    return "".join(out)

CANON = "walk(if type == \"number\" then . * 1 else . end)"
WRAP = "try ((" + CANON + " | ({})) | " + CANON + " | tojson) catch (\"\\u0001ERR\" + tojson)"


def worker(path, start):
    import jq

    sys.stdout.reconfigure(encoding="utf-8")
    cases = json.load(open(path, encoding="utf-8"))
    for i in range(start, len(cases)):
        c = cases[i]
        try:
            prog = jq.compile(WRAP.format(double_literals(c["f"])))
        except ValueError:
            out = ["\u0001COMPILE"]
        else:
            out = list(prog.input_text(c["in"]))
        print(i, json.dumps(out), flush=True)


def main(out_dir):
    path = out_dir + "/cases.json"
    total = len(json.load(open(path, encoding="utf-8")))
    results = [None] * total
    start = 0
    while start < total:
        proc = subprocess.Popen(
            [sys.executable, "-I", __file__, "--worker", path, str(start)],
            stdout=subprocess.PIPE,
            text=True,
            encoding="utf-8",
        )
        lines = []
        got = start

        def read():
            for line in proc.stdout:
                lines.append(line)

        reader = threading.Thread(target=read, daemon=True)
        reader.start()
        while True:
            seen = len(lines)
            reader.join(5)
            if not reader.is_alive():
                break
            if len(lines) == seen:
                proc.kill()
                reader.join()
                break
        for line in lines:
            i, _, rest = line.partition(" ")
            results[int(i)] = json.loads(rest)
            got = int(i) + 1
        proc.wait()
        if got < total:
            print(f"case {got} timed out or crashed jq", file=sys.stderr)
            got += 1
        start = got
    json.dump(results, open(out_dir + "/expected.json", "w", encoding="utf-8"))
    print(f"{sum(r is not None for r in results)} of {total} answered")


if __name__ == "__main__":
    if sys.argv[1] == "--worker":
        worker(sys.argv[2], int(sys.argv[3]))
    else:
        main(sys.argv[1])
