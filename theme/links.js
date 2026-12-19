// Two link fixes mdBook doesn't make itself.
(function () {
  // Pages under docs/mods/ are gathered from each mod's own docs/ folder, so their
  // "edit" link points at the mod's file, not at the generated copy.
  const edit = /\/edit\/main\/docs\/mods\/([^/]+)\//;
  for (const link of document.querySelectorAll('a[href*="/edit/main/docs/mods/"]')) {
    link.href = link.href.replace(edit, '/edit/main/mods/$1/docs/');
  }
  // A README.md is built as index.html, but links to it still say README.html.
  for (const link of document.querySelectorAll('a[href]')) {
    const href = link.getAttribute('href');
    if (/^[a-z]+:/i.test(href)) continue;
    const fixed = href.replace(/(^|\/)README\.html(?=$|#)/, '$1index.html');
    if (fixed !== href) link.setAttribute('href', fixed);
  }
})();
