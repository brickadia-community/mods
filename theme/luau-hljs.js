// Luau highlighting for mdBook's bundled highlight.js (10.x), which only knows Lua. This is
// that Lua grammar with Luau's keywords, backtick strings, and integer literals added.
(function () {
  if (typeof hljs === 'undefined') return;

  var lua = hljs.getLanguage('lua');
  if (!lua || typeof lua.rawDefinition !== 'function') return;

  var definition = lua.rawDefinition();
  definition.name = 'Luau';
  definition.keywords.keyword += ' continue export type typeof';
  // `type(value)` is a function, and `type Name = ...` a keyword. Only one list can have it.
  definition.keywords.built_in = definition.keywords.built_in
    .split(/\s+/)
    .filter(function (word) {
      return word !== 'type';
    })
    .join(' ');
  definition.contains.unshift(
    {
      className: 'string',
      begin: '`',
      end: '`',
      contains: [
        hljs.BACKSLASH_ESCAPE,
        { className: 'subst', begin: /\{/, end: /\}/ },
      ],
    },
    { className: 'number', begin: /\b(?:0x[\da-f_]+|0b[01_]+|\d[\d_]*)i\b/i }
  );
  hljs.registerLanguage('luau', function () {
    return definition;
  });

  // book.js ran before Luau was registered
  document.querySelectorAll('code.language-luau').forEach(function (block) {
    block.textContent = block.textContent;
    hljs.highlightBlock(block);
  });
})();
