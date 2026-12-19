// List or unpack a packed mod (.brz) without the game, using brs-js.
//
//   node tools/brz.mjs list   <mod.brz>
//   node tools/brz.mjs unpack <mod.brz> [out folder] [--force]
//
// unpack writes into the out folder (default: the .brz name without its
// extension, next to it) and refuses a folder that already has files in it
// unless --force is given. Paths in the archive that would land outside the
// out folder are refused. Run `npm install` in tools/ once first.
import { existsSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from 'node:fs';
import { basename, dirname, extname, join, resolve, sep } from 'node:path';
import { brdb } from 'brs-js';

const usage = 'usage: node tools/brz.mjs list <mod.brz>\n       node tools/brz.mjs unpack <mod.brz> [out folder] [--force]';

function fail(message) {
  console.error(message);
  process.exit(1);
}

// One path segment that is safe to write on Windows, macOS and Linux.
const RESERVED = /^(con|prn|aux|nul|com[0-9]|lpt[0-9])(\..*)?$/i;
function checkPath(path) {
  const parts = path.split('/');
  for (const part of parts) {
    if (part === '' || part === '.' || part === '..') return `empty or relative segment in ${JSON.stringify(path)}`;
    if (/[\\:*?"<>|\x00-\x1f]/.test(part)) return `character not allowed in a file name in ${JSON.stringify(path)}`;
    if (RESERVED.test(part) || /[. ]$/.test(part)) return `name not allowed on Windows in ${JSON.stringify(path)}`;
  }
  return null;
}

// A packed mod is a few MB; these stop a crafted archive from filling memory or disk.
const MAX_FILES = 5000;
const MAX_TOTAL_BYTES = 256 * 1024 * 1024;

// The size a file says it unpacks to, read from the index without unpacking it.
// BrzReader keeps blob sizes internally; -1 when that isn't available.
function declaredSize(reader, path) {
  const found = reader.findFileByPath?.(path);
  const id = found?.contentId;
  if (id === undefined || id < 0) return 0;
  const size = reader.blobs?.[id]?.sizeUncompressed;
  return typeof size === 'number' ? size : -1;
}

function checkSizes(reader, paths) {
  if (paths.length > MAX_FILES) fail(`refusing: ${paths.length} files, more than ${MAX_FILES}`);
  let total = 0;
  for (const path of paths) {
    const size = declaredSize(reader, path);
    if (size < 0) continue;
    total += size;
    if (total > MAX_TOTAL_BYTES) fail(`refusing: the files unpack to more than ${MAX_TOTAL_BYTES} bytes`);
  }
}

function open(file) {
  if (!file) fail(usage);
  try {
    return brdb.BrzReader.from(new Uint8Array(readFileSync(file)));
  } catch (err) {
    fail(`${file}: not a readable .brz (${err.message})`);
  }
}

const args = process.argv.slice(2);
const force = args.includes('--force');
const [command, file, outArg] = args.filter(a => a !== '--force');

if (command === 'list') {
  const reader = open(file);
  const paths = reader.listPaths();
  checkSizes(reader, paths);
  for (const path of paths) {
    const size = declaredSize(reader, path);
    console.log(`${String(size >= 0 ? size : reader.readFile(path).length).padStart(9)}  ${path}`);
  }
} else if (command === 'unpack') {
  const reader = open(file);
  const out = resolve(outArg ?? join(dirname(file), basename(file, extname(file))));
  if (existsSync(out) && readdirSync(out).length > 0 && !force) {
    fail(`${out} already has files in it; pass --force to write into it anyway`);
  }

  const paths = reader.listPaths();
  checkSizes(reader, paths);
  const seen = new Map();
  for (const path of paths) {
    const problem = checkPath(path);
    if (problem) fail(`refusing to unpack: ${problem}`);
    const key = path.toLowerCase();
    if (seen.has(key)) fail(`refusing to unpack: ${seen.get(key)} and ${path} differ only in case`);
    seen.set(key, path);
    const target = resolve(out, ...path.split('/'));
    if (!target.startsWith(out + sep)) fail(`refusing to unpack: ${path} lands outside ${out}`);
  }

  let written = 0;
  for (const path of paths) {
    const target = resolve(out, ...path.split('/'));
    const data = reader.readFile(path);
    written += data.length;
    if (written > MAX_TOTAL_BYTES) fail(`stopped: the files unpack to more than ${MAX_TOTAL_BYTES} bytes`);
    mkdirSync(dirname(target), { recursive: true });
    writeFileSync(target, data);
  }
  console.log(`unpacked ${paths.length} files into ${out}`);
} else {
  fail(usage);
}
