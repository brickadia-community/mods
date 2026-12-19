"""Format or check every .luau file with StyLua (settings in stylua.toml, skips in .styluaignore).

StyLua doesn't read the game's integer literals (0xffi, 10i), so each one is hidden as the
plain number followed by a --[[i]] comment while StyLua runs, then put back.

usage: python tools/stylua.py [--check] [paths...]   (default paths: mods examples)
"""

import fnmatch
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
INTEGER = re.compile(r"\b(0[xX][0-9a-fA-F_]+|0[bB][01_]+|[0-9][0-9_]*)i\b")
MARK = "--[[i]]"
# StyLua can move the comment past a list's comma: "5, --[[i]]" goes back to "5i,"
UNMARK = re.compile(r"[ \t]*([,;]?)[ \t]*--\[\[i\]\]")


def ignored() -> list[str]:
    path = ROOT / ".styluaignore"
    if not path.exists():
        return []
    lines = path.read_text(encoding="utf-8").splitlines()
    return [line.strip() for line in lines if line.strip() and not line.startswith("#")]


def files(paths: list[str]) -> list[Path]:
    skip = ignored()
    out = []
    for p in paths:
        base = ROOT / p
        for f in sorted([base] if base.is_file() else base.rglob("*.luau")):
            rel = f.relative_to(ROOT).as_posix()
            if any(fnmatch.fnmatch(rel, pattern) for pattern in skip):
                continue
            if "/.cache/" in f"/{rel}" or "/node_modules/" in f"/{rel}":
                continue
            out.append(f)
    return out


def format_text(text: str, path: Path) -> str:
    if MARK in text:
        raise ValueError(f"{path}: already holds {MARK}, which the integer masking uses")
    masked = INTEGER.sub(lambda m: m.group(1) + MARK, text)
    run = subprocess.run(
        ["stylua", "--config-path", str(ROOT / "stylua.toml"), "--stdin-filepath", str(path), "-"],
        input=masked.encode("utf-8"),
        capture_output=True,
    )
    if run.returncode != 0:
        raise ValueError(f"{path}: {run.stderr.decode('utf-8', 'replace').strip()}")
    out = UNMARK.sub(lambda m: "i" + m.group(1), run.stdout.decode("utf-8"))
    if len(INTEGER.findall(out)) != len(INTEGER.findall(text)) or MARK in out:
        raise ValueError(f"{path}: StyLua moved an integer literal's suffix; format it by hand")
    return out


def main() -> int:
    args = sys.argv[1:]
    check = "--check" in args
    paths = [a for a in args if a != "--check"] or ["mods", "examples"]
    bad = errors = 0
    for f in files(paths):
        text = f.read_text(encoding="utf-8")
        try:
            out = format_text(text, f)
        except ValueError as e:
            print(e)
            errors += 1
            continue
        if out == text:
            continue
        bad += 1
        rel = f.relative_to(ROOT).as_posix()
        if check:
            print(f"not formatted: {rel}")
        else:
            f.write_bytes(out.encode("utf-8"))
            print(f"formatted: {rel}")
    if check:
        print(f"{bad} file(s) not formatted, {errors} error(s)")
    return 1 if errors or (check and bad) else 0


if __name__ == "__main__":
    sys.exit(main())
