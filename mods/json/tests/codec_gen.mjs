// Generates the codec corpus: JSON texts (valid and broken) with the result Node gives for
// each, as Luau chunks that tests/codec_run.luau checks in game.
//
//   node mods/json/tests/fetch.mjs            # JSONTestSuite, optional
//   node mods/json/tests/codec_gen.mjs <out dir> [count] [seed]
//
// Expected for each case: "ok:" .. JSON.stringify(JSON.parse(text), null, indent), or
// "err:" .. the SyntaxError message. json refuses NaN and infinities and limits nesting
// to 512 levels, so those cases expect its own messages instead.
import { mkdirSync, readdirSync, readFileSync, writeFileSync, existsSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '../../..');
const OUT = process.argv[2];
const COUNT = Number(process.argv[3] ?? 20000);
let seed = Number(process.argv[4] ?? 1);
if (!OUT) throw new Error('usage: codec_gen.mjs <out dir> [count] [seed]');

// xorshift32
function rnd() {
  seed ^= seed << 13; seed >>>= 0;
  seed ^= seed >>> 17;
  seed ^= seed << 5; seed >>>= 0;
  return seed / 4294967296;
}
const int = n => Math.floor(rnd() * n);
const pick = a => a[int(a.length)];

const CHARS = ['a', 'b', 'Z', '0', ' ', '"', '\\', '/', '\n', '\t', '\u0001', '\u001f', '\u007f', 'é', 'ß', '中', ' ', '😀', '𝄞', '�', '\ud800', '\udc00', '{', '[', ',', ':'];
function randString() {
  let s = '';
  const len = int(8);
  for (let i = 0; i < len; i++) s += pick(CHARS);
  return s;
}
// a string literal for s in a random style: escapes, \u forms, raw characters
function writeString(s) {
  let out = '"';
  for (const ch of s) {
    const c = ch.codePointAt(0);
    const style = int(5);
    if (ch === '"' || ch === '\\') out += '\\' + ch;
    else if (c < 0x20) out += pick(['\\u' + c.toString(16).padStart(4, '0'), '\\u' + c.toString(16).padStart(4, '0').toUpperCase(), { 8: '\\b', 9: '\\t', 10: '\\n', 12: '\\f', 13: '\\r' }[c] ?? '\\u00' + c.toString(16).padStart(2, '0')]);
    else if (c >= 0xd800 && c <= 0xdfff) out += '\\u' + c.toString(16);
    else if (style === 0 && c < 0x10000) out += '\\u' + c.toString(16).padStart(4, '0');
    else if (style === 0) {
      const hi = Math.floor((c - 0x10000) / 0x400) + 0xd800, lo = ((c - 0x10000) % 0x400) + 0xdc00;
      out += '\\u' + hi.toString(16) + '\\u' + lo.toString(16).toUpperCase();
    } else if (style === 1 && ch === '/') out += '\\/';
    else out += ch;
  }
  return out + '"';
}
const NUMS = ['0', '-0', '1', '-1', '0.5', '1e5', '1E-5', '1.5e+300', '1e400', '-1e400', '1e-400', '123456789012345678901234567890', '9007199254740993', '0.1', '0.30000000000000004', '5e-324', '2.2250738585072011e-308', '1.7976931348623157e308', '1.7976931348623159e308', '4.9406564584124654e-324', '2.4703282292062328e-324', '1e21', '1e20', '1e-7', '1e-6', '0.000001', '100', '1.0', '1.000000000000000111', '7.0e-10', '-123.456e-7'];
function randNumber() {
  const k = int(6);
  if (k === 0) return pick(NUMS);
  if (k === 1) return String(int(2000000) - 1000000);
  if (k === 2) {
    // a random double written with 1 to 20 digits
    const buf = new DataView(new ArrayBuffer(8));
    buf.setUint32(0, int(4294967296)); buf.setUint32(4, int(4294967296));
    const x = buf.getFloat64(0);
    if (!Number.isFinite(x)) return '1';
    return x.toPrecision(1 + int(20)).replace('+', pick(['+', '']));
  }
  if (k === 3) return (rnd() * 10 ** (int(40) - 20)).toString();
  if (k === 4) return (int(100000) / 1000).toFixed(int(6));
  return (rnd() * 2 - 1).toExponential(int(18)).replace('e', pick(['e', 'E']));
}
function ws() {
  return int(4) === 0 ? pick([' ', '\n', '\t', '\r\n', '  ', ' \n ']) : '';
}
function randValue(depth) {
  const k = depth > 4 ? int(4) : int(7);
  if (k === 0) return randNumber();
  if (k === 1) return writeString(randString());
  if (k === 2) return pick(['true', 'false', 'null']);
  if (k === 3) return randNumber();
  if (k === 4 || k === 5) {
    const n = int(5);
    const items = [];
    for (let i = 0; i < n; i++) items.push(ws() + randValue(depth + 1) + ws());
    return '[' + (n ? items.join(',') : ws()) + ']';
  }
  const n = int(5);
  const items = [];
  for (let i = 0; i < n; i++) {
    const key = int(4) === 0 ? String(pick([0, 1, 2, 10, 4294967294, 4294967295, -1, '01', 'a'])) : randString();
    items.push(ws() + writeString(key) + ws() + ':' + ws() + randValue(depth + 1) + ws());
    if (int(10) === 0 && items.length) items.push(items[int(items.length)]);
  }
  return '{' + (items.length ? items.join(',') : ws()) + '}';
}
const BREAK = ['', ' ', '"', '\\', '{', '}', '[', ']', ',', ':', '-', '.', 'e', '0', '1', 'x', 't', 'n', 'u', '\u0000', '\n', '😀', 'é', '+', 'E', 'NaN', 'Infinity'];
function mutate(s) {
  const k = int(4);
  const at = int(s.length + 1);
  if (k === 0) return s.slice(0, at);
  if (k === 1) return s.slice(0, at) + s.slice(at + 1 + int(3));
  if (k === 2) return s.slice(0, at) + pick(BREAK) + s.slice(at);
  return s.slice(0, at) + pick(BREAK) + s.slice(at + 1);
}

const LIMIT_DEPTH = 512;
function depthOf(v) {
  if (v === null || typeof v !== 'object') return 0;
  let d = 0;
  for (const x of Object.values(v)) d = Math.max(d, depthOf(x));
  return d + 1;
}
// the first non-finite number in the order JSON.stringify visits values
function nonFinite(v) {
  if (typeof v === 'number') return Number.isFinite(v) ? null : v;
  if (v === null || typeof v !== 'object') return null;
  for (const x of Object.values(v)) {
    const r = nonFinite(x);
    if (r !== null) return r;
  }
  return null;
}
// JSON.stringify(v, null, indent), built from JSON.stringify of each key and scalar: after
// many calls Node 25's stringify can write one object key as another (seen: a "\u0001" key
// written as "\\"), which its key cache seems to cause.
function stringify(v, indent) {
  const gap = typeof indent === 'number' ? ' '.repeat(Math.min(10, Math.max(0, Math.floor(indent)))) : typeof indent === 'string' ? indent.slice(0, 10) : '';
  const go = (x, cur) => {
    if (x === null || typeof x !== 'object') return JSON.stringify(x);
    const inner = cur + gap;
    const open = gap ? '\n' + inner : '';
    const close = gap ? '\n' + cur : '';
    if (Array.isArray(x)) {
      if (!x.length) return '[]';
      return '[' + open + x.map(y => go(y, inner)).join(',' + open) + close + ']';
    }
    const keys = Object.keys(x);
    if (!keys.length) return '{}';
    return '{' + open + keys.map(k => JSON.stringify(String(k)) + (gap ? ': ' : ':') + go(x[k], inner)).join(',' + open) + close + '}';
  };
  return go(v, '');
}
function expected(text, indent) {
  let v;
  try {
    v = JSON.parse(text);
  } catch (e) {
    return 'err:' + e.message;
  }
  if (depthOf(v) > LIMIT_DEPTH) return `err:JSON is nested more than ${LIMIT_DEPTH} levels deep`;
  const bad = nonFinite(v);
  if (bad !== null) return `err:JSON can't hold ${bad > 0 ? 'inf' : '-inf'}: only finite numbers`;
  return 'ok:' + stringify(v, indent);
}

const cases = [];
const INDENTS = [undefined, undefined, undefined, 2, 4, '\t', 'ab', 12, 'abcdefghijklm'];
function add(text) {
  text = Buffer.from(text, 'utf8').toString('utf8'); // a cut surrogate pair reads as U+FFFD, as in game
  let indent = pick(INDENTS);
  let exp = expected(text, indent);
  if (exp.length > 30000) {
    indent = undefined;
    exp = expected(text, indent);
  }
  cases.push([text, indent, exp]);
}

// JSONTestSuite's parsing files that are valid UTF-8 (the game's strings are UTF-8)
const suite = join(ROOT, '.cache', 'tests', 'JSONTestSuite');
let suiteCount = 0, suiteSkipped = 0;
if (existsSync(suite)) {
  for (const f of readdirSync(suite).filter(f => f.endsWith('.json')).sort()) {
    const buf = readFileSync(join(suite, f));
    const text = buf.toString('utf8');
    if (!Buffer.from(text, 'utf8').equals(buf) || buf.length > 20000) { suiteSkipped++; continue; }
    add(text);
    suiteCount++;
  }
}
// nesting at and past the limit
for (const d of [511, 512, 513, 600]) {
  add('['.repeat(d) + ']'.repeat(d));
  add('{"a":'.repeat(d) + '1' + '}'.repeat(d));
}
// short texts, where the error messages quote the whole text, and the 21-unit boundary
for (let len = 15; len <= 25; len++) add('[' + '1,'.repeat((len - 3) / 2 | 0) + 'x]'.slice(0, len));
while (cases.length < COUNT) {
  const v = randValue(0);
  const r = int(3);
  add(r === 0 ? ws() + v + ws() : r === 1 ? mutate(v) : mutate(mutate(v)));
}

// Luau chunks: bytes outside printable ASCII as decimal escapes
function lua(s) {
  if (s === undefined) return 'nil';
  if (typeof s === 'number') return String(s);
  let out = '"';
  for (const b of Buffer.from(s, 'utf8')) {
    if (b === 34 || b === 92) out += '\\' + String.fromCharCode(b);
    else if (b >= 32 && b < 127) out += String.fromCharCode(b);
    else out += '\\' + String(b).padStart(3, '0');
  }
  return out + '"';
}
mkdirSync(OUT, { recursive: true });
let chunk = [], size = 0, n = 0;
const flush = () => {
  if (!chunk.length) return;
  writeFileSync(join(OUT, `codec_${n++}.luau`), 'return {\n' + chunk.join('') + '}\n');
  chunk = []; size = 0;
};
for (const [text, indent, exp] of cases) {
  const line = `{ ${lua(text)}, ${lua(indent)}, ${lua(exp)} },\n`;
  if (size + line.length > 200000) flush();
  chunk.push(line); size += line.length;
}
flush();
console.log(`${cases.length} cases (${suiteCount} from JSONTestSuite, ${suiteSkipped} skipped as not UTF-8 or large) in ${n} chunks; ${cases.filter(c => c[2].startsWith('err:')).length} errors`);
