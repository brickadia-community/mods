set windows-shell := ["powershell", "-NoProfile", "-Command"]

python := if os_family() == "windows" { "python" } else { "python3" }

# list the recipes
default:
    @just --list

# gather each mod's docs into docs/mods and build the book into book/
docs:
    {{python}} tools/gather_docs.py
    mdbook build

# fail if the gathered docs or SUMMARY.md are out of date, as CI does
docs-check:
    {{python}} tools/gather_docs.py --check
    mdbook build

# serve the book locally, rebuilding on change
serve:
    {{python}} tools/gather_docs.py
    mdbook serve --open

# format every .luau file with StyLua (settings in stylua.toml)
fmt:
    python tools/stylua.py

# fail if any .luau file isn't formatted
fmt-check:
    python tools/stylua.py --check

# check every text file against .editorconfig
ec-check:
    python tools/editorconfig_check.py

# copy mods into a Saved/Mods folder: just install <Saved/Mods> lib_helpers (add --update, --link or --all)
install mods_dir +args:
    {{python}} tools/install.py "{{mods_dir}}" {{args}}

# install brz.mjs's dependency (once)
tools-setup:
    cd tools; npm install

# list or unpack a packed mod: just brz list <file.brz>, just brz unpack <file.brz> <folder>
brz +args:
    node tools/brz.mjs {{args}}
