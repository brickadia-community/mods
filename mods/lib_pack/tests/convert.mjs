// Turns the suites that tests/fetch.mjs downloaded into one Luau module of cases,
// .cache/tests/cases/suites.luau, for tests/suites.luau to run in game:
//
//   - kawanet/msgpack-test-suite: each value with every encoding the suite lists;
//   - CBOR: cbor/test-vectors appendix_a.json and the RFC 8949 Appendix A table, with the
//     expected value from the decoded JSON or the diagnostic notation;
//   - Z85: the RFC 32 test case and the reference implementation's test data.
//
//   node mods/lib_pack/tests/convert.mjs
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { FILES, cached } from './fetch.mjs';

const read = (dir) => readFileSync(cached(FILES.find((f) => f.dir === dir)), 'utf8');
const OUT = join(dirname(cached(FILES[0])), '..', 'cases', 'suites.luau');

// Luau source -------------------------------------------------------------------------

const bytesOf = (hex) => Buffer.from(hex.replace(/[^0-9a-f]/gi, ''), 'hex');

function luaString(buf) {
  let s = '"';
  for (const b of buf) {
    if (b >= 0x20 && b < 0x7f && b !== 0x22 && b !== 0x5c) s += String.fromCharCode(b);
    else s += '\\x' + b.toString(16).padStart(2, '0');
  }
  return s + '"';
}
const luaText = (str) => luaString(Buffer.from(str, 'utf8'));

const TWO53 = 2n ** 53n;
const INT64_MIN = -(2n ** 63n);
const INT64_MAX = 2n ** 63n - 1n;

// A whole number as Luau: a number literal within 2^53, the game's integer type within
// signed 64 bits, else the nearest double (and a note that it isn't exact).
function luaInt(big) {
  if (big >= -TWO53 && big <= TWO53) return { src: big.toString(), exact: true };
  if (big >= INT64_MIN && big <= INT64_MAX) return { src: `integer.fromstring("${big}")`, exact: true };
  return { src: Number(big).toString(), exact: Number(big) === Number(big) && BigInt(Number(big)) === big };
}

function luaNumber(x) {
  if (Number.isNaN(x)) return '(0/0)';
  if (x === Infinity) return 'math.huge';
  if (x === -Infinity) return '-math.huge';
  if (Object.is(x, -0)) return '-0.0';
  return x.toString();
}

// A JSON value (a test-suite "decoded" value) as Luau.
function luaJson(v) {
  if (v === null) return 'P.null';
  if (typeof v === 'boolean') return String(v);
  if (typeof v === 'number') return luaNumber(v);
  if (typeof v === 'string') return luaText(v);
  if (Array.isArray(v)) return `P.array({ ${v.map(luaJson).join(', ')} })`;
  const keys = Object.keys(v);
  return `P.map({ ${keys.map((k) => `[${luaText(k)}] = ${luaJson(v[k])}`).join(', ')} }, { ${keys.map(luaText).join(', ')} })`;
}

// MessagePack -------------------------------------------------------------------------

function msgpackCases() {
  const suite = JSON.parse(read('msgpack-test-suite'));
  const cases = [];
  for (const [group, list] of Object.entries(suite)) {
    list.forEach((c, i) => {
      const name = `${group} #${i + 1}`;
      const encodings = c.msgpack.map((h) => luaString(bytesOf(h)));
      let value, encodeValue, note = null, timestamp = null;
      if ('nil' in c) value = 'P.null';
      else if ('bool' in c) value = String(c.bool);
      else if ('binary' in c) {
        value = luaString(bytesOf(c.binary));
        encodeValue = `P.bytes(${value})`;
      } else if ('bignum' in c) {
        const r = luaInt(BigInt(c.bignum));
        value = r.src;
        if (!r.exact) {
          note = `${c.bignum} isn't exact in Luau: it decodes to the nearest number`;
          encodeValue = null;
        }
      } else if ('number' in c) value = luaNumber(c.number);
      else if ('string' in c) value = luaText(c.string);
      else if ('array' in c || 'map' in c) value = luaJson(c.array ?? c.map);
      else if ('timestamp' in c) {
        timestamp = c.timestamp;
        value = null;
        encodeValue = `P.msgpack.timestamp(${c.timestamp[0]}, ${c.timestamp[1]})`;
      } else if ('ext' in c) {
        value = `P.ext(${c.ext[0]}, ${luaString(bytesOf(c.ext[1]))})`;
      } else throw new Error(`unknown msgpack case ${name}`);
      if (encodeValue === undefined) encodeValue = value;
      cases.push(
        `{ name = ${luaText(name)}, value = ${value ?? 'nil'}, encode = ${encodeValue ?? 'nil'}, ` +
          `timestamp = ${timestamp ? `{ ${timestamp[0]}, ${timestamp[1]} }` : 'nil'}, ` +
          `note = ${note ? luaText(note) : 'nil'}, encodings = { ${encodings.join(', ')} } }`,
      );
    });
  }
  return cases;
}

// CBOR diagnostic notation (RFC 8949 section 8), as far as Appendix A uses it -----------

function parseDiag(text, hexBytes) {
  let i = 0;
  const ws = () => {
    while (/\s/.test(text[i] ?? '')) i++;
  };
  const expect = (ch) => {
    ws();
    if (text[i] !== ch) throw new Error(`diag "${text}": expected ${ch} at ${i}`);
    i++;
  };
  const value = () => {
    ws();
    const rest = text.slice(i);
    let m;
    if ((m = /^(-?Infinity|NaN|true|false|null|undefined)/.exec(rest))) {
      i += m[0].length;
      return { Infinity: 'math.huge', '-Infinity': '-math.huge', NaN: '(0/0)', true: 'true', false: 'false', null: 'P.null', undefined: 'P.cbor.undefined' }[m[0]];
    }
    if ((m = /^simple\((\d+)\)/.exec(rest))) {
      i += m[0].length;
      return `P.cbor.simple(${m[1]})`;
    }
    if ((m = /^h'([0-9a-fA-F]*)'/.exec(rest))) {
      i += m[0].length;
      return `P.bytes(${luaString(bytesOf(m[1]))})`;
    }
    if ((m = /^(\d+)\(/.exec(rest))) {
      i += m[0].length;
      const inner = value();
      expect(')');
      return `P.cbor.tag(${m[1]}, ${inner})`;
    }
    if (text[i] === '"') {
      let j = i + 1;
      while (text[j] !== '"') j += text[j] === '\\' ? 2 : 1;
      const str = JSON.parse(text.slice(i, j + 1));
      i = j + 1;
      return luaText(str);
    }
    if (text[i] === '(') {
      // an indefinite-length string: its chunks joined
      expect('(');
      expect('_');
      const parts = [];
      for (;;) {
        ws();
        if (text[i] === ')') {
          i++;
          break;
        }
        parts.push(value());
        ws();
        if (text[i] === ',') i++;
      }
      const bytes = parts.every((p) => p.startsWith('P.bytes('));
      const inner = parts.map((p) => (bytes ? p.slice(8, -1) : p)).join(' .. ');
      return bytes ? `P.bytes(${inner})` : `(${inner})`;
    }
    if (text[i] === '[' || text[i] === '{') {
      const map = text[i] === '{';
      i++;
      ws();
      if (text[i] === '_') i++;
      const items = [];
      const keys = [];
      for (;;) {
        ws();
        if (text[i] === (map ? '}' : ']')) {
          i++;
          break;
        }
        const a = value();
        if (map) {
          expect(':');
          items.push(`[${a}] = ${value()}`);
          keys.push(a);
        } else items.push(a);
        ws();
        if (text[i] === ',') i++;
      }
      return map ? `P.map({ ${items.join(', ')} }, { ${keys.join(', ')} })` : `P.array({ ${items.join(', ')} })`;
    }
    if ((m = /^-?\d+(\.\d+)?(e[+-]?\d+)?/i.exec(rest))) {
      i += m[0].length;
      if (m[1] || m[2]) return luaNumber(Number(m[0]));
      const big = BigInt(m[0]);
      const head = hexBytes[0];
      if (head === 0xc2 || head === 0xc3) {
        return `P.cbor.tag(${head - 0xc0}, P.bytes(${luaString(hexBytes.subarray(2))}))`;
      }
      return luaInt(big).src;
    }
    throw new Error(`diag "${text}": can't read at ${i}`);
  };
  const v = value();
  ws();
  if (i !== text.length) throw new Error(`diag "${text}": extra text at ${i}`);
  return v;
}

// The value of a decoded JSON item, made exact from the bytes where JSON can't say: bignum
// tags, and integers past 2^53.
function cborExpected(item, hexBytes) {
  const head = hexBytes[0];
  if ('diagnostic' in item) return parseDiag(item.diagnostic, hexBytes);
  if (head === 0xc2 || head === 0xc3) return `P.cbor.tag(${head - 0xc0}, P.bytes(${luaString(hexBytes.subarray(2))}))`;
  if ((head >> 5) <= 1 && typeof item.decoded === 'number' && !Number.isSafeInteger(item.decoded)) {
    let v = 0n;
    for (const b of hexBytes.subarray(1)) v = v * 256n + BigInt(b);
    return luaInt(head >> 5 === 1 ? -1n - v : v).src;
  }
  return luaJson(item.decoded);
}

function cborCases() {
  const vectors = JSON.parse(read('cbor-test-vectors'));
  const roundtrip = new Map(vectors.map((v) => [v.hex, v.roundtrip]));
  const cases = [];
  const add = (source, hex, expected, rt) => {
    const b = bytesOf(hex);
    let note = null;
    let invalid = null;
    if (/^1bffffffffffffffff$/.test(hex)) note = '18446744073709551615 isn\'t exact in Luau: it decodes to the nearest number';
    // RFC 7049 allowed simple values below 32 in the two-byte form; RFC 8949 (3.3) doesn't
    if (/^f8[01][0-9a-f]$/.test(hex)) invalid = 'not well-formed under RFC 8949 section 3.3';
    cases.push(
      `{ name = ${luaText(`${source} ${hex}`)}, bytes = ${luaString(b)}, value = ${invalid ? 'nil' : expected}, ` +
        `roundtrip = ${rt && !note && !invalid}, note = ${note ? luaText(note) : 'nil'}, invalid = ${invalid ? luaText(invalid) : 'nil'} }`,
    );
  };
  for (const v of vectors) add('test-vectors', v.hex, cborExpected(v, bytesOf(v.hex)), v.roundtrip);

  // RFC 8949 Appendix A, Table 6: "|diagnostic | 0xhex |" rows, some over several lines
  const rfc = read('rfc8949');
  const start = rfc.indexOf('|Diagnostic');
  const end = rfc.indexOf('Table 6: Examples of Encoded CBOR Data Items');
  const rows = [];
  let diag = '', hex = '';
  for (const line of rfc.slice(start, end).split(/\r?\n/)) {
    const m = /^\s*\|(.*)\|(.*)\|\s*$/.exec(line);
    if (m && !/^\s*\|Diagnostic/.test(line)) {
      diag += m[1].trimEnd() + ' ';
      hex += m[2].trim();
    } else if (/^\s*\+-+/.test(line) && hex) {
      rows.push([diag.trim().replace(/\s+/g, ' ').replace(/\[ /g, '[').replace(/ ,/g, ','), hex.replace(/^0x/, '')]);
      diag = hex = '';
    }
  }
  for (const [d, h] of rows) {
    add('rfc8949', h, parseDiag(d.replace(/, (\d)/g, ', $1'), bytesOf(h)), roundtrip.get(h) === true);
  }
  return { cases, rfcRows: rows.length };
}

// Z85 ---------------------------------------------------------------------------------

function z85Cases() {
  const src = read('zeromq-rfc32-src');
  const readme = read('zeromq-rfc32');
  const arrays = {};
  for (const m of src.matchAll(/byte (\w+) \[\d+\] = \{([^}]*)\}/g)) {
    arrays[m[1]] = Buffer.from(m[2].match(/0x[0-9a-fA-F]{2}/g).map((x) => parseInt(x, 16)));
  }
  const cases = [];
  for (const m of src.matchAll(/encoded = Z85_encode \((\w+), sizeof \(\w+\)\);[\s\S]*?streq \(encoded, "([^"]+)"\)/g)) {
    cases.push(`{ name = "spec_32.c ${m[1]}", bytes = ${luaString(arrays[m[1]])}, text = ${luaText(m[2])} }`);
  }
  // the README's test case: the byte table and the character table after it
  const bytes = Buffer.from(readme.match(/\| (0x[0-9A-F]{2}) /g).map((x) => parseInt(x.slice(2), 16)));
  const chars = readme
    .slice(readme.indexOf('SHALL encode as the following'))
    .match(/\| (\S) /g)
    .map((x) => x[2])
    .join('');
  cases.push(`{ name = "RFC 32 test case", bytes = ${luaString(bytes)}, text = ${luaText(chars)} }`);
  cases.push(`{ name = "spec_32.c empty", bytes = "", text = "" }`);
  cases.push(`{ name = "spec_32.c three bytes", bytes = ${luaString(arrays.test_data_1.subarray(0, 3))}, text = nil }`);
  // keys the reference encodes without printing: a round trip only
  for (const k of ['client_public', 'client_secret', 'server_public', 'server_secret']) {
    cases.push(`{ name = "spec_32.c ${k}", bytes = ${luaString(arrays[k])}, text = false }`);
  }
  return cases;
}

const mp = msgpackCases();
const { cases: cb, rfcRows } = cborCases();
const z = z85Cases();
const body =
  '-- Generated by tests/convert.mjs from the downloaded suites. Do not edit.\n' +
  'return function(P)\n\treturn {\n' +
  `\t\tmsgpack = {\n${mp.map((c) => '\t\t\t' + c + ',').join('\n')}\n\t\t},\n` +
  `\t\tcbor = {\n${cb.map((c) => '\t\t\t' + c + ',').join('\n')}\n\t\t},\n` +
  `\t\tz85 = {\n${z.map((c) => '\t\t\t' + c + ',').join('\n')}\n\t\t},\n` +
  '\t}\nend\n';
mkdirSync(dirname(OUT), { recursive: true });
writeFileSync(OUT, body);
console.log(`msgpack ${mp.length} cases, cbor ${cb.length} (${rfcRows} from RFC 8949), z85 ${z.length} -> ${OUT}`);
