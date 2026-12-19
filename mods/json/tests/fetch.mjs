// Downloads the official test suites json is checked against, pinned by commit and
// sha256, into .cache/tests/<suite>/ at the repo root (git-ignored):
//
//   node mods/json/tests/fetch.mjs
//
// - JSONTestSuite (github.com/nst/JSONTestSuite, MIT): test_parsing/*.json, for the decoder.
// - jq's tests (github.com/jqlang/jq, MIT): tests/jq.test and tests/man.test (the manual's
//   examples), for queries.
//
// Downloads are data only: nothing here runs them, and the tarball is read in memory.
import { createHash } from 'node:crypto';
import { mkdirSync, writeFileSync, existsSync, readFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { gunzipSync } from 'node:zlib';

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '../../..');
const CACHE = join(ROOT, '.cache', 'tests');

const SUITES = [
  {
    name: 'JSONTestSuite',
    url: 'https://codeload.github.com/nst/JSONTestSuite/tar.gz/1ef36fa01286573e846ac449e8683f8833c5b26a',
    sha256: '32ab2fb37cc26679dbd9164dbb7053bcef10134643d53cb0cef45de7680dcdcc',
    tar: /^[^/]+\/test_parsing\/([^/]+\.json)$/,
  },
  {
    name: 'jq',
    url: 'https://raw.githubusercontent.com/jqlang/jq/34f7186b86743a083a589741b6cea95293524108/tests/jq.test',
    sha256: '329689763b651096989bd8260b643731083fc5fd17f6bd7834d158713f738cbd',
    file: 'jq.test',
  },
  {
    name: 'jq',
    url: 'https://raw.githubusercontent.com/jqlang/jq/34f7186b86743a083a589741b6cea95293524108/tests/man.test',
    sha256: '3c25698e94d5199c75b784cc361cda9c6775389eb61f8f4fb05fde1a757ae3f9',
    file: 'man.test',
  },
];

// The files of a ustar archive whose names match re, as { name: Buffer }.
function untar(buf, re) {
  const out = {};
  let off = 0;
  let longName = null;
  while (off + 512 <= buf.length) {
    const head = buf.subarray(off, off + 512);
    if (head.every(b => b === 0)) break;
    const field = (a, b) => head.subarray(a, b).toString('latin1').replace(/\0.*$/s, '');
    let name = field(0, 100);
    const prefix = field(345, 500);
    if (prefix) name = prefix + '/' + name;
    const size = parseInt(field(124, 136).trim() || '0', 8);
    const type = field(156, 157);
    const body = buf.subarray(off + 512, off + 512 + size);
    off += 512 + Math.ceil(size / 512) * 512;
    if (type === 'L') {
      longName = body.toString('utf8').replace(/\0.*$/s, '');
      continue;
    }
    if (longName) {
      name = longName;
      longName = null;
    }
    if (type === 'g' || type === 'x') continue;
    const m = re.exec(name);
    if (m && (type === '0' || type === '')) out[m[1]] = Buffer.from(body);
  }
  return out;
}

const update = process.argv.includes('--print-hashes');
for (const s of SUITES) {
  const dir = join(CACHE, s.name);
  const stamp = join(dir, (s.file ?? 'suite') + '.sha256');
  if (!update && existsSync(stamp) && readFileSync(stamp, 'utf8') === s.sha256) {
    console.log(`${s.name}: cached`);
    continue;
  }
  const res = await fetch(s.url);
  if (!res.ok) throw new Error(`${s.url}: HTTP ${res.status}`);
  const buf = Buffer.from(await res.arrayBuffer());
  const sha = createHash('sha256').update(buf).digest('hex');
  if (update) {
    console.log(`${s.name} ${s.file ?? 'tarball'}: ${sha}`);
    continue;
  }
  if (sha !== s.sha256) throw new Error(`${s.url}: sha256 ${sha}, expected ${s.sha256}`);
  mkdirSync(dir, { recursive: true });
  if (s.tar) {
    const files = untar(gunzipSync(buf), s.tar);
    for (const [name, body] of Object.entries(files)) writeFileSync(join(dir, name), body);
    console.log(`${s.name}: ${Object.keys(files).length} files`);
  } else {
    writeFileSync(join(dir, s.file), buf);
    console.log(`${s.name}: ${s.file}`);
  }
  writeFileSync(stamp, s.sha256);
}
