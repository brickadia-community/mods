"""Check the repo's text files against .editorconfig: UTF-8, LF line endings, a final newline,
no trailing white space (except Markdown), the indent style, and Luau's max_line_length.

usage: python tools/editorconfig_check.py [--max N]   (--max: how many problems to print)
"""

import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SKIP_DIRS = {".git", "book", ".cache", "node_modules", ".claude", ".scratch"}
BINARY = {".jpg", ".jpeg", ".png", ".gif", ".webp", ".ico", ".ttf", ".otf", ".woff", ".woff2",
          ".brz", ".brdb", ".zip", ".gz", ".wasm", ".bin", ".pdf"}
# a Luau long string or long comment opens with [[ or [=[ and closes with ]] or ]=]
LONG_OPEN = re.compile(r"\[(=*)\[")


def glob_regex(glob: str) -> re.Pattern:
    """An .editorconfig section glob as a regex over repo-relative paths."""
    out, i = "", 0
    while i < len(glob):
        c = glob[i]
        if glob.startswith("**", i):
            out, i = out + ".*", i + 2
            continue
        if c == "*":
            out += "[^/]*"
        elif c == "?":
            out += "[^/]"
        elif c == "{":
            j = glob.index("}", i)
            out += "(?:" + "|".join(re.escape(x) for x in glob[i + 1 : j].split(",")) + ")"
            i = j
        else:
            out += re.escape(c)
        i += 1
    # a glob without a slash matches the file name in any folder
    return re.compile(("(?:.*/)?" if "/" not in glob else "") + out.lstrip("/") + "$")


def sections() -> list:
    out, current = [], None
    for raw in (ROOT / ".editorconfig").read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line or line.startswith(("#", ";")):
            continue
        if line.startswith("[") and line.endswith("]"):
            current = (glob_regex(line[1:-1]), {})
            out.append(current)
        elif "=" in line and current is not None:
            k, v = (x.strip() for x in line.split("=", 1))
            current[1][k.lower()] = v.lower()
    return out


SECTIONS = sections()


def props(rel: str) -> dict:
    out = {}
    for rx, values in SECTIONS:
        if rx.match(rel):
            out.update(values)
    return out


def text_files():
    """Every file git would track (tracked or not ignored), minus binaries."""
    run = subprocess.run(
        ["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard"],
        cwd=ROOT,
        capture_output=True,
        check=True,
    )
    for name in sorted(set(run.stdout.decode("utf-8").split("\0")) - {""}):
        p = ROOT / name
        rel = Path(name)
        if any(part in SKIP_DIRS for part in rel.parts) or not p.is_file():
            continue
        if p.suffix.lower() not in BINARY:
            yield p


def long_string_lines(lines: list[str]) -> set[int]:
    """Indexes of lines that start inside a Luau long string or long comment."""
    inside, close, out = False, "", set()
    for i, line in enumerate(lines):
        if inside:
            out.add(i)
        pos = 0
        while True:
            if inside:
                j = line.find(close, pos)
                if j < 0:
                    break
                inside, pos = False, j + len(close)
            else:
                m = LONG_OPEN.search(line, pos)
                if not m:
                    break
                inside, close, pos = True, "]" + m.group(1) + "]", m.end()
    return out


def check(p: Path) -> list[str]:
    rel = p.relative_to(ROOT).as_posix()
    raw = p.read_bytes()
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError:
        return [f"{rel}: not UTF-8"]
    if raw.startswith(b"\xef\xbb\xbf"):
        return [f"{rel}: starts with a byte order mark"]
    out = []
    if "\r" in text:
        out.append(f"{rel}: has CR line endings")
    if text and not text.endswith("\n"):
        out.append(f"{rel}: no final newline")
    lines = text.split("\n")
    pr = props(rel)
    tabs = pr.get("indent_style") == "tab"
    spaces = pr.get("indent_style") == "space"
    trim = pr.get("trim_trailing_whitespace") == "true"
    luau = p.suffix in (".luau", ".lua")
    skip = long_string_lines(lines) if luau else set()
    limit = int(pr["max_line_length"]) if pr.get("max_line_length", "off").isdigit() else None
    width = int(pr.get("indent_size", "4")) if pr.get("indent_size", "").isdigit() else 4
    for i, line in enumerate(lines, 1):
        if trim and line != line.rstrip(" \t"):
            out.append(f"{rel}:{i}: trailing white space")
        if limit and len(line.expandtabs(width)) > limit:
            out.append(f"{rel}:{i}: {len(line.expandtabs(width))} columns, over {limit}")
        if i - 1 in skip or not line.strip():
            continue
        indent = line[: len(line) - len(line.lstrip(" \t"))]
        if tabs and " " in indent:
            out.append(f"{rel}:{i}: indented with spaces")
        if spaces and "\t" in indent:
            out.append(f"{rel}:{i}: indented with tabs")
    return out


def main() -> int:
    args = sys.argv[1:]
    most = int(args[args.index("--max") + 1]) if "--max" in args else 50
    problems, files = [], 0
    for p in text_files():
        files += 1
        problems += check(p)
    for line in problems[:most]:
        print(line)
    if len(problems) > most:
        print(f"... and {len(problems) - most} more")
    print(f"{files} files, {len(problems)} problem(s)")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
