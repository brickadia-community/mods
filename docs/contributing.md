# Contributing

## Add a mod

1. Put the mod in a folder in `mods/`, named after its `modId`.
2. Give it a `docs/` folder (the game ignores it and packing leaves it out):
   - `docs/README.md`: what the mod does, a quick start, and a table of its gates with every
     port;
   - `docs/api.md`: its Lua API, every function with its arguments, return values, and errors,
     and a short example;
   - more pages if it needs them. Each page's first `# Heading` is its title in the sidebar.

   Link between pages with relative links. A link out of `docs/` (to `../server/foo.luau`, say)
   becomes a link to the file on GitHub.
3. Add it to the table in the repo's `README.md`.

By adding a mod you agree to license it (code, docs, and images) under the MIT License, as the
rest of the repo is. Anything inside it under another license (a font, an icon, or code
copied from elsewhere) must allow that, and its `docs/README.md` must credit it.

## Build the docs

The book is [mdBook](https://rust-lang.github.io/mdBook/). Each mod's `docs/` folder is
copied into it by a script, which also fills in the Mods section of `docs/SUMMARY.md`:

```sh
python3 tools/gather_docs.py
mdbook serve
```

Commit the updated `docs/SUMMARY.md` with your mod: the site's build checks it is current.
Pushes to `main` publish the site to GitHub Pages.

## Style

- American English (color, gray, center, license)
- Luau is indented with tabs, 100 columns wide. `.editorconfig` sets this up in most editors,
  and `just fmt` formats with [StyLua](https://github.com/JohnnyMorganz/StyLua) using
  `stylua.toml`.
- LF line endings.
- No real players' names or ids in examples: use made-up ones like `ExamplePlayer`.
