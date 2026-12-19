// Builds the query corpus: jq's own tests (fetched by fetch.mjs) and generated filter and
// document pairs. tests/jq_expect.py asks jq for the answers, then this script writes Luau
// chunks that tests/jq_run.luau checks in game.
//
//   node mods/json/tests/fetch.mjs
//   node mods/json/tests/jq_cases.mjs gen <out dir> [count] [seed]   # -> cases.json
//   python -I mods/json/tests/jq_expect.py <out dir>                  # -> expected.json
//   node mods/json/tests/jq_cases.mjs chunks <out dir>                # -> jq_N.luau
import { mkdirSync, readFileSync, writeFileSync, existsSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '../../..');
const [MODE, OUT] = process.argv.slice(2);
if (!OUT || (MODE !== 'gen' && MODE !== 'chunks')) throw new Error('usage: jq_cases.mjs gen|chunks <out dir> [count] [seed]');

// Features json leaves out; suite tests that use them are skipped.
const UNSUPPORTED = [
  /\blabel\b/, /\bbreak\b/, /\?\/\//, /\binputs?\b/, /\$__prog_args/, /\bimport\b/, /\binclude\b/, /\bmodulemeta\b/,
  /\bget_search_list\b/, /\b(to|from|truncate_)stream\b/, /\bstr[fp]time\b/, /\bstrflocaltime\b/, /\bmktime\b/,
  /\bgmtime\b/, /\blocaltime\b/, /\bnow\b/, /\b(to|from)date/, /\bdate(add|sub)?\b/, /\bdateiso/, /\bhalt(_error)?\b/,
  /\$ENV\b/, /\benv\b/, /\bhave_(decnum|literal_numbers)\b/, /\bsignificand\b/, /\b[lt]?gamma\b/, /\bfrexp\b/,
  /\bldexp\b/, /\bscalbl?n?\b/, /\bnearbyint\b/, /\brint\b/, /\blogb\b/, /\bdrem\b/, /\bmodf\b/, /\bexpm1\b/,
  /\blog1p\b/, /\bcbrt\b/, /\bbuiltins\b/, /\binput_filename\b/, /\binput_line_number\b/, /\bdebug\(/, /\bstderr\b/,
  // jq's own JSON parser words its errors differently from json (JavaScript's)
  /\bfromjson\b.*\bcatch\b/,
  /\bascii\b/, /\bgetpath\/1\b/, /\b_[a-z]/, /\b(splits|sub|gsub|test|match|capture|scan)\b.*\b[lp]"/, /#/,
];
// Cases where jq keeps a number's source text (1.000, 1E2, 100000000000000000001)
const LITERAL = /(\d\.\d*0\b|\d[eE][-+]?\d|\d{17,})/;

function suiteCases() {
  const out = [];
  for (const name of ['jq.test', 'man.test']) {
    const file = join(ROOT, '.cache', 'tests', 'jq', name);
    if (!existsSync(file)) { console.log(`no ${file}: run fetch.mjs for jq's own tests`); continue; }
    const lines = readFileSync(file, 'utf8').split('\n');
    let i = 0;
    while (i < lines.length) {
      const line = lines[i];
      if (line.trim() === '' || line.startsWith('#')) { i++; continue; }
      const start = i + 1;
      const block = [];
      while (i < lines.length && lines[i].trim() !== '') { block.push(lines[i]); i++; }
      let prog, input;
      if (block[0].startsWith('%%FAIL')) { prog = block[1]; input = 'null'; }
      else { prog = block[0]; input = block[1]; }
      if (prog === undefined || input === undefined) continue;
      const src = `${name}:${start}`;
      if (UNSUPPORTED.some(re => re.test(prog)) || LITERAL.test(prog)) continue;
      try { JSON.parse(input); } catch { continue; }
      out.push({ src, f: prog, in: input });
    }
  }
  return out;
}

// xorshift32
let seed = 1;
function rnd() {
  seed ^= seed << 13; seed >>>= 0;
  seed ^= seed >>> 17;
  seed ^= seed << 5; seed >>>= 0;
  return seed / 4294967296;
}
const int = n => Math.floor(rnd() * n);
const pick = a => a[int(a.length)];

const KEYS = ['a', 'b', 'c', 'x', 'name', 'value', 'key', 'a b', ''];
const STRINGS = ['', 'a', 'b', 'abc', 'a,b', 'Hello World', 'ü', '😀x', '1', '2.5', 'null', 'aXbX', ' pad ', 'ab\ncd', 'é中'];
const NUMS = [0, 1, 2, 3, -1, -2, 10, 0.5, -1.5, 2.25, 0.001, 123456.789, 12345678, 100];
function doc(depth) {
  const r = int(depth > 0 ? 10 : 6);
  if (r < 2) return pick(NUMS);
  if (r < 4) return pick(STRINGS);
  if (r === 4) return pick([true, false]);
  if (r === 5) return null;
  if (r < 8) { const n = int(4); const a = []; for (let i = 0; i < n; i++) a.push(doc(depth - 1)); return a; }
  const n = int(4); const o = {}; for (let i = 0; i < n; i++) o[pick(KEYS)] = doc(depth - 1); return o;
}
// jq literal text for a value, numbers in jq's canonical form
function lit(v) {
  return JSON.stringify(v);
}

const ATOMS = ['.', '.a', '.b', '.x', '.[0]', '.[1]', '.[-1]', '.[1:]', '.[:2]', '.[-2:]', '.[]', '.[]?', '..', '."a b"', '.a.b', '.a[0]?',
  '.[]?.a?', 'null', 'true', 'false', '0', '1', '2', '-1', '0.5', '"a"', '"abc"', '"a,b"', '[]', '{}', '[1,2]', '{"a":1}', 'keys', 'length', 'type', 'not',
  'add', 'tostring', 'tojson', 'sort', 'reverse', 'unique', 'min', 'max', 'flatten', 'to_entries', 'from_entries', '[paths]', 'values',
  'numbers', 'strings', 'arrays', 'objects', 'scalars', 'iterables', 'empty', 'ascii_downcase', 'ascii_upcase', 'explode', 'tonumber',
  'floor', 'sqrt', 'keys_unsorted', 'any', 'all', 'utf8bytelength', '@base64', '@base64d', '@json', '@text', '@html', '@uri', 'infinite',
  'nan | isnan', 'isinfinite', 'isnormal', 'transpose', 'ltrimstr("a")', 'rtrimstr("c")', 'first', 'last', 'nth(1)', 'join(",")',
  'join("-")', 'map(type)', 'tojson | fromjson', '[.[] | numbers]', 'length > 1', 'type == "array"', '.[0] // "none"', 'not | not',
  '[.. | scalars]', 'with_entries(.value |= tostring)', '[splits(",")]', 'test("a")', 'ascii_downcase | test("b")', 'split(",")', 'ceil', 'round', 'fabs',
  'trim', 'ltrim', 'rtrim', 'abs', 'toarray', 'pick(.a)', '[limit(2; .[]?)]', 'getpath(["a","b"])', 'paths(type == "number")', '[leaf_paths]',
  'implode', '@csv', '@tsv', '@sh', '[.[]?] | @csv', 'error', '$__loc__', 'splits("a")', 'getpath(["a"])', 'combinations', '[combinations(2)]',
];
const KEYEXPR = ['"a"', '"b"', '"x"', '0', '1', '.a', '"value"', '-1'];
const PATHS = ['.a', '.b', '.[0]', '.[]', '.a.b', '.[1:]', '.[]?', '(.a, .b)', '.[] | select(type == "number")', 'first(.[]?)', '.a // .b',
  'empty', 'getpath(["a","x"])', '..', 'if type == "object" then .a else .[0] end', '.[-1]', '.x[2]', 'recurse(.[]?; type != "string")', '.[0:1]', 'last(.[]?)', 'limit(1; .[]?)'];
const FUNCS1 = ['select', 'map', 'map_values', 'has', 'contains', 'inside', 'index', 'indices', 'rindex', 'startswith', 'endswith',
  'ltrimstr', 'rtrimstr', 'trimstr', 'split', 'join', 'sort_by', 'group_by', 'unique_by', 'min_by', 'max_by', 'first', 'last', 'add',
  'any', 'all', 'isempty', 'with_entries', 'in', 'flatten', 'tostring', 'error', 'walk', 'recurse', 'test', 'match', 'capture', 'scan',
  'ascii_downcase', 'del', 'paths', 'splits'];
const BINOPS = ['|', ',', '+', '-', '*', '/', '%', '==', '!=', '<', '<=', '>', '>=', 'and', 'or', '//'];
const ASSIGN = ['=', '|=', '+=', '-=', '*=', '//='];

function expr(d) {
  if (d <= 0) return pick(ATOMS);
  const r = int(30);
  const sub = () => expr(d - 1);
  switch (r) {
    case 0: case 1: case 2: return `${sub()} ${pick(BINOPS)} ${sub()}`;
    case 3: return `-(${sub()})`;
    case 4: return `[${sub()}]`;
    case 5: return `{a: ${expr(d - 1).replace(/,/g, ' | ')}}`;
    case 6: return `{(${pick(['"k"', '.a', 'tostring', '"a","b"'])}): (${sub()})}`;
    case 7: return pick(['{a}', '{a, b: 1}', '{"x": .b, c: (1,2)}', '{$__loc__}', '{(.[]? | strings): 1}', '{a: .a?}']);
    case 8: return `if ${sub()} then ${sub()} else ${sub()} end`;
    case 9: return `if ${sub()} then ${sub()} elif ${sub()} then ${sub()} end`;
    case 10: return `try ${pick(ATOMS)}`;
    case 11: return `try (${sub()}) catch ${pick(['.', 'type', 'length', '"caught"'])}`;
    case 12: return `(${sub()})?`;
    case 13: { const f = pick(FUNCS1); return `${f}(${sub()})`; }
    case 14: return `${pick(PATHS)} ${pick(ASSIGN)} ${pick(['1', '"x"', '.', 'null', '[.]', 'empty', 'length', '. + 1', '(1,2)', 'tostring'])}`;
    case 15: return `del(${pick(PATHS)})`;
    case 16: return `[path(${pick(PATHS)})]`;
    case 17: return `reduce ${pick(['.[]?', 'range(3)', '(1,2,3)', '.. | numbers', 'empty'])} as $x (${pick(['0', 'null', '[]', '.'])}; ${pick(['. + $x', '[$x, .]', '$x', 'empty', '. , $x', 'if $x > 1 then . else $x end'])})`;
    case 18: return `[foreach ${pick(['.[]?', 'range(4)', '(1,"a",null)'])} as $x (${pick(['0', 'null', '[]'])}; ${pick(['. + $x', '[$x]', '$x', 'empty'])}${pick(['', '; [$x, .]', '; empty', '; ., $x'])})]`;
    case 19: return `${sub()} as $v | ${pick(['$v', '[$v, .]', '{v: $v}', '$v + 1', '. == $v'])}`;
    case 20: return `"\\(${sub()})-\\(${sub()})"`;
    case 21: return `@${pick(['base64', 'json', 'html', 'uri', 'text', 'sh', 'csv', 'tsv'])} "x\\(${sub()})"`;
    case 22: return `[limit(${pick(['0', '1', '2', '-1', '1.5'])}; ${sub()})]`;
    case 23: return `[range(${pick(['3', '0; 3', '0; 10; 3', '5; 0; -2', '0; 1; 0.25', '-1', '"a"'])})]`;
    case 24: return `[first(${sub()}), last(${sub()})]`;
    case 25: return `nth(${pick(['0', '1', '-1'])}; ${sub()})`;
    case 26: return pick([`def f: ${sub()}; [f, f]`, `def f(g): [g, g]; f(${sub()})`, `def f($v): $v; f(${sub()})`, `def f(g): def h: g; h | g; f(${sub()})`]);
    case 27: return `. as [$p, $q] | [$q, $p]`;
    case 28: return `[.[]? | ${pick(['until(. > 3; . + 1)', 'select(. != null)', 'tostring | ascii_upcase', 'type', 'tojson'])}]`;
    default: return `${sub()} | ${sub()}`;
  }
}

if (MODE === 'gen') {
  const COUNT = Number(process.argv[4] ?? 20000);
  seed = Number(process.argv[5] ?? 1) || 1;
  const cases = suiteCases();
  const fromSuite = cases.length;
  for (let i = 0; i < COUNT; i++) {
    const f = expr(1 + int(3));
    cases.push({ src: `gen:${i}`, f, in: JSON.stringify(doc(3)) });
  }
  mkdirSync(OUT, { recursive: true });
  writeFileSync(join(OUT, 'cases.json'), JSON.stringify(cases));
  console.log(`${cases.length} cases (${fromSuite} from jq's tests)`);
} else {
  const cases = JSON.parse(readFileSync(join(OUT, 'cases.json'), 'utf8'));
  const expected = JSON.parse(readFileSync(join(OUT, 'expected.json'), 'utf8'));
  // jq's own messages where json words them differently: compare only that it failed
  const ERROR_ONLY = /\b(fromjson|test|match|capture|scan|splits?|sub|gsub|@base64d)\b/;
  function lua(s) {
    if (typeof s === 'boolean') return String(s);
    let out = '"';
    for (const b of Buffer.from(s, 'utf8')) {
      if (b === 34 || b === 92) out += '\\' + String.fromCharCode(b);
      else if (b >= 32 && b < 127) out += String.fromCharCode(b);
      else out += '\\' + String(b).padStart(3, '0');
    }
    return out + '"';
  }
  let chunk = [], size = 0, n = 0, kept = 0, skipped = 0;
  const flush = () => {
    if (!chunk.length) return;
    writeFileSync(join(OUT, `jq_${n++}.luau`), 'return {\n' + chunk.join('') + '}\n');
    chunk = []; size = 0;
  };
  cases.forEach((c, i) => {
    const want = expected[i];
    // timeouts and huge outputs are left out
    if (want === null || JSON.stringify(want).length > 20000) { skipped++; return; }
    const line = `{ ${lua(c.src)}, ${lua(c.f)}, ${lua(c.in)}, { ${want.map(lua).join(', ')} }, ${ERROR_ONLY.test(c.f)} },\n`;
    if (size + line.length > 200000) flush();
    chunk.push(line); size += line.length; kept++;
  });
  flush();
  console.log(`${kept} cases in ${n} chunks, ${skipped} left out (jq timed out or output too large)`);
}
