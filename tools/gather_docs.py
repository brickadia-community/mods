"""Gather every mod's docs/ folder into the book.

mdBook reads one source folder (docs/), but each mod keeps its own pages in
mods/<mod>/docs/. This copies them to docs/mods/<mod>/, adds a short header from the
mod's bundle.json, writes the docs/mods/README.md index of every mod, and fills
the mods section of docs/SUMMARY.md between its marker comments.

Links in a mod's pages that leave its docs/ folder (to ../server/x.luau, say)
are rewritten to the file on GitHub, since the book doesn't carry source files.

Usage: python3 tools/gather_docs.py [--check]
--check fails, after gathering, if docs/SUMMARY.md was out of date, so CI
catches a summary that wasn't regenerated before a commit.
"""

import json
import os
import re
import shutil
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DOCS = ROOT / "docs"
MODS = ROOT / "mods"
OUT = DOCS / "mods"
SUMMARY = DOCS / "SUMMARY.md"
REPO = "https://github.com/brickadia-community/mods"
BRANCH = "main"
START, END = "<!-- mods:start -->", "<!-- mods:end -->"

LINK = re.compile(r"(\]\()([^)\s]+)(\))")


def write(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        f.write(text)


def find_mods():
    mods = []
    for d in sorted(MODS.iterdir()):
        bundle = d / "bundle.json"
        if not d.is_dir() or d.name.startswith(".") or not bundle.is_file():
            continue
        meta = json.loads(bundle.read_text(encoding="utf-8"))
        if meta.get("type") != "Mod":
            continue
        mods.append((d, meta))
    return mods


def title_of(md: Path) -> str:
    for line in md.read_text(encoding="utf-8").splitlines():
        if line.startswith("# "):
            return line[2:].strip()
    return md.stem.replace("-", " ").replace("_", " ").title()


def rewrite_links(text: str, page: Path, docs_dir: Path, mod_dir: Path) -> str:
    """Point links that leave the mod's docs/ folder at the book page, or at the file on GitHub."""

    def fix(m: re.Match) -> str:
        target = m.group(2)
        if re.match(r"^[a-z][a-z0-9+.-]*:", target) or target.startswith("#"):
            return m.group(0)
        path, _, anchor = target.partition("#")
        resolved = (page.parent / path).resolve()
        try:
            resolved.relative_to(docs_dir.resolve())
            return m.group(0)
        except ValueError:
            pass
        try:
            rel = resolved.relative_to(ROOT).as_posix()
        except ValueError:
            raise SystemExit(f"{page}: link {target!r} leaves the repo")
        parts = rel.split("/")
        if len(parts) > 3 and parts[0] == "mods" and parts[2] == "docs" and (MODS / parts[1] / "bundle.json").is_file():
            # another mod's docs page: link to its page in the book
            here = Path("mods", mod_dir.name, page.relative_to(docs_dir)).parent
            there = Path("mods", parts[1], *parts[3:])
            link = Path(os.path.relpath(there, here)).as_posix() + (f"#{anchor}" if anchor else "")
            return m.group(1) + link + m.group(3)
        if len(parts) > 1 and parts[0] == "docs" and parts[1] != "mods" and resolved.is_file():
            # a page of the book itself: link to it inside the book
            here = Path("mods", mod_dir.name, page.relative_to(docs_dir)).parent
            link = Path(os.path.relpath(Path(*parts[1:]), here)).as_posix() + (f"#{anchor}" if anchor else "")
            return m.group(1) + link + m.group(3)
        kind = "tree" if resolved.is_dir() else "blob"
        url = f"{REPO}/{kind}/{BRANCH}/{rel}" + (f"#{anchor}" if anchor else "")
        return m.group(1) + url + m.group(3)

    return LINK.sub(fix, text)


def header(d: Path, meta: dict) -> str:
    deps = [x.get("modId") for x in meta.get("dependencies", []) if x.get("modId") != "base"]
    rows = [
        ("Mod id", f"`{meta.get('modId', d.name)}`"),
        ("Version", meta.get("version", "?")),
        ("Needs", ", ".join(f"`{x}`" for x in deps) if deps else "nothing beyond the base game"),
        ("Source", f"[mods/{d.name}/]({REPO}/tree/{BRANCH}/mods/{d.name})"),
    ]
    lines = ["| | |", "|---|---|"] + [f"| {k} | {v} |" for k, v in rows]
    return "\n".join(lines) + "\n"


def gather(d: Path, meta: dict):
    """Copy one mod's docs; return its summary lines, or None if it has none."""
    docs_dir = d / "docs"
    readme = docs_dir / "README.md"
    if not readme.is_file():
        return None
    dest = OUT / d.name
    for src in sorted(docs_dir.rglob("*")):
        if src.is_dir():
            continue
        target = dest / src.relative_to(docs_dir)
        if src.suffix != ".md":
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(src, target)
            continue
        text = rewrite_links(src.read_text(encoding="utf-8"), src, docs_dir, d)
        if src == readme:
            lines = text.split("\n")
            at = next((i for i, l in enumerate(lines) if l.startswith("# ")), -1)
            lines.insert(at + 1, "\n" + header(d, meta))
            text = "\n".join(lines)
        write(target, text)
    name = meta.get("name") or d.name
    entries = [f"  - [{name}](mods/{d.name}/README.md)"]
    pages = [p for p in sorted(docs_dir.rglob("*.md")) if p != readme]
    for p in pages:
        rel = p.relative_to(docs_dir).as_posix()
        entries.append(f"    - [{title_of(p)}](mods/{d.name}/{rel})")
    return entries


def main() -> int:
    check = "--check" in sys.argv[1:]
    if OUT.exists():
        shutil.rmtree(OUT)
    OUT.mkdir(parents=True)

    mods = find_mods()
    entries, index = [], [
        "# Mods",
        "",
        "Every mod in this repo. Each one is a folder in `mods/`; see",
        "[Install mods](../installing.md) to get them into your server.",
        "",
        "| Mod | Id | Version | What it does |",
        "|---|---|---|---|",
    ]
    for d, meta in mods:
        lines = gather(d, meta)
        name = meta.get("name") or d.name
        link = f"[{name}]({d.name}/README.md)" if lines else name
        # The in-game description points at this book, so drop that line here.
        desc = re.sub(
            r"\s*Docs(, credits,)? and source: \S+\s*$", "", meta.get("description") or ""
        )
        desc = " ".join(desc.split()).replace("|", "\\|")
        index.append(f"| {link} | `{meta.get('modId', d.name)}` | {meta.get('version', '?')} | {desc} |")
        if lines:
            entries += lines
    write(OUT / "README.md", "\n".join(index) + "\n")

    summary = SUMMARY.read_text(encoding="utf-8")
    if START not in summary or END not in summary:
        raise SystemExit(f"{SUMMARY}: missing {START} / {END}")
    head, rest = summary.split(START, 1)
    _, tail = rest.split(END, 1)
    block = "\n".join(["- [Mods](mods/README.md)"] + entries)
    updated = f"{head}{START}\n{block}\n{END}{tail}"
    if updated != summary:
        write(SUMMARY, updated)
        if check:
            print("docs/SUMMARY.md was out of date: run tools/gather_docs.py and commit it")
            return 1
    print(f"gathered {sum(1 for d, _ in mods if (d / 'docs' / 'README.md').is_file())} of {len(mods)} mods' docs")
    return 0


if __name__ == "__main__":
    sys.exit(main())
