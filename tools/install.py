"""Copy or link mods from this repo into the game's Saved/Mods folder.

The game loads mods only from folders directly inside Saved/Mods, so each mod
is copied there whole, or linked with --link (a symlink, or a junction on
Windows when symlinks aren't allowed), so that a git pull updates it in place.

Usage:
  python3 tools/install.py <Saved/Mods> <mod> [<mod> ...]
  python3 tools/install.py <Saved/Mods> --all
--all installs every library in mods/; an example in examples/ is installed by name.
Add --link to link instead of copying.
Add --update to replace mods that are already there. Only a folder whose
bundle.json has the same modId as the repo's copy, or a link to this repo's
copy, is replaced. A replaced copy keeps the fields of its old bundle.json that
the repo doesn't set (the gallery's id, authors, tags and the like); the
repo's type, modId, name, version, description and dependencies win. Every
other file is replaced with the repo's. The new copy is put together beside the
old one and swapped in, so a failed copy leaves the old one in place.
"""

import json
import os
import shutil
import stat
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def mod_id(folder: Path):
    bundle = folder / "bundle.json"
    if not bundle.is_file():
        return None
    try:
        meta = json.loads(bundle.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None
    return meta.get("modId") if meta.get("type") == "Mod" else None


def is_link(path: Path) -> bool:
    """A symlink, or on Windows any reparse point (a junction made by --link)."""
    try:
        info = os.lstat(path)
    except OSError:
        return False
    if stat.S_ISLNK(info.st_mode):
        return True
    attrs = getattr(info, "st_file_attributes", 0)
    return bool(attrs & getattr(stat, "FILE_ATTRIBUTE_REPARSE_POINT", 0))


def make_link(src: Path, dest: Path) -> str:
    try:
        os.symlink(src, dest, target_is_directory=True)
        return "linked"
    except OSError:
        if os.name != "nt":
            raise
    # Windows without symlink rights: a junction needs none.
    subprocess.run(["cmd", "/c", "mklink", "/J", str(dest), str(src)], check=True, capture_output=True)
    return "linked (junction)"


def remove(dest: Path) -> None:
    if is_link(dest):
        # unlink the link itself, never what it points at
        try:
            dest.unlink()
        except (IsADirectoryError, PermissionError, OSError):
            os.rmdir(dest)
    else:
        shutil.rmtree(dest)


# the bundle.json fields this repo owns; any other field an installed copy has
# (written by the game or for the gallery) is kept on --update
REPO_FIELDS = ("type", "modId", "name", "version", "description", "dependencies")


def read_bundle(folder: Path):
    try:
        return json.loads((folder / "bundle.json").read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None


def version_key(v) -> tuple:
    """(major, minor, patch) of a version like "1.2.3", or None when it isn't one."""
    parts = str(v).split(".")
    if len(parts) != 3 or not all(x.isdigit() for x in parts):
        return None
    return tuple(int(x) for x in parts)


def merge_bundle(dest: Path, old: dict) -> list:
    """Put the old copy's extra fields back into the new copy's bundle.json. A version the
    old copy had that is higher than the repo's (bumped for an upload) is kept too."""
    new = read_bundle(dest)
    if not isinstance(new, dict) or not isinstance(old, dict):
        return []
    kept = [k for k in old if k not in REPO_FIELDS]
    mine, theirs = version_key(old.get("version")), version_key(new.get("version"))
    keep_version = mine is not None and theirs is not None and mine > theirs
    if keep_version:
        kept.append(f"version {old['version']} (the repo has {new['version']})")
    if not kept:
        return []
    merged = dict(old)
    for k in REPO_FIELDS:
        if k in new:
            merged[k] = new[k]
        else:
            merged.pop(k, None)
    if keep_version:
        merged["version"] = old["version"]
    text = json.dumps(merged, indent="\t", ensure_ascii=False) + "\n"
    with open(dest / "bundle.json", "w", encoding="utf-8", newline="\n") as f:
        f.write(text)
    return kept


def replace_copy(src: Path, dest: Path, old_bundle):
    """Copy src over the real folder dest, keeping dest until the new copy is complete."""
    staged = dest.with_name(f".{dest.name}.installing")
    backup = dest.with_name(f".{dest.name}.old")
    for leftover in (staged, backup):
        if leftover.exists() and not is_link(leftover):
            shutil.rmtree(leftover)
    shutil.copytree(src, staged)
    try:
        kept = merge_bundle(staged, old_bundle)
    except BaseException:
        shutil.rmtree(staged, ignore_errors=True)
        raise
    os.replace(dest, backup)
    try:
        os.replace(staged, dest)
    except BaseException:
        os.replace(backup, dest)
        shutil.rmtree(staged, ignore_errors=True)
        raise
    shutil.rmtree(backup, ignore_errors=True)
    how = "copied"
    if kept:
        how += f" (kept {', '.join(kept)} from the old bundle.json)"
    return how


def repo_mods():
    """Every mod in mods/ and examples/, by folder name."""
    found = {}
    for folder in ("mods", "examples"):
        base = ROOT / folder
        if base.is_dir():
            found.update({d.name: d for d in sorted(base.iterdir()) if d.is_dir() and mod_id(d)})
    return found


def main(argv) -> int:
    flags = {a for a in argv if a.startswith("--")}
    args = [a for a in argv if not a.startswith("--")]
    unknown = flags - {"--all", "--update", "--link"}
    if unknown or not args or ("--all" not in flags and len(args) < 2):
        print(__doc__.strip())
        return 2
    target = Path(args[0]).resolve()
    if not target.is_dir():
        print(f"{target} is not a folder (expected the game's Saved/Mods)")
        return 2
    if target == ROOT or ROOT in target.parents:
        print("the target is inside this repo; give the game's Saved/Mods folder")
        return 2

    mods = repo_mods()
    libraries = [n for n, d in mods.items() if d.parent.name == "mods"]
    names = libraries if "--all" in flags else args[1:]
    missing = [n for n in names if n not in mods]
    if missing:
        print("not mods in this repo: " + ", ".join(missing))
        print("available: " + ", ".join(mods))
        return 2

    failed = False
    for name in names:
        src, dest = mods[name], target / name
        if dest.exists() or is_link(dest):
            if "--update" not in flags:
                print(f"skipped {name}: {dest} exists (add --update to replace it)")
                failed = True
                continue
            ours = is_link(dest) and dest.resolve() == src.resolve()
            if not ours and (is_link(dest) or not dest.is_dir() or mod_id(dest) != mod_id(src)):
                print(f"skipped {name}: {dest} isn't this mod (its modId differs), so it was left alone")
                failed = True
                continue
            old_bundle = None if ours else read_bundle(dest)
            if "--link" in flags and isinstance(old_bundle, dict) and any(k not in REPO_FIELDS for k in old_bundle):
                print(f"skipped {name}: its bundle.json has fields the repo doesn't set, and a link would drop them; update it without --link")
                failed = True
                continue
            if "--link" in flags or is_link(dest):
                remove(dest)
            else:
                try:
                    how = replace_copy(src, dest, old_bundle)
                except OSError as err:
                    print(f"skipped {name}: {err} (the installed copy was left as it was)")
                    failed = True
                    continue
                print(f"{how} {name} -> {dest}")
                continue
        if "--link" in flags:
            how = make_link(src, dest)
        else:
            shutil.copytree(src, dest)
            how = "copied"
        print(f"{how} {name} -> {dest}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
