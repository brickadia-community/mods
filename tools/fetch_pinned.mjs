// Downloads pinned test files for the mods' offline test scripts. Each file must match its
// sha256 and lands in its own folder under .cache/tests/ at the repo root, which git
// ignores. A file already there with the right sha256 isn't downloaded again. The files
// are data: nothing here runs or unpacks them.
//
// A file is { dir, name, url, sha256 }. A mod's fetch.mjs lists its files and calls
// fetchAll(FILES) when run as a script.
import { createHash } from 'node:crypto';
import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..');
const CACHE = join(ROOT, '.cache', 'tests');

const sha = (bytes) => createHash('sha256').update(bytes).digest('hex');

// Where a file lands in the cache.
export function cached(file) {
  return join(CACHE, file.dir, file.name);
}

async function fetchOne(file) {
  const path = cached(file);
  if (existsSync(path) && sha(readFileSync(path)) === file.sha256) {
    return `ok      ${file.dir}/${file.name}`;
  }
  const res = await fetch(file.url);
  if (!res.ok) {
    throw new Error(`${file.url}: HTTP ${res.status}`);
  }
  const bytes = Buffer.from(await res.arrayBuffer());
  const got = sha(bytes);
  if (got !== file.sha256) {
    throw new Error(`${file.dir}/${file.name}: sha256 ${got}, expected ${file.sha256}`);
  }
  mkdirSync(dirname(path), { recursive: true });
  writeFileSync(path, bytes);
  return `fetched ${file.dir}/${file.name} (${bytes.length} bytes)`;
}

// Downloads every file, prints a line for each, and exits with 1 if any failed.
export async function fetchAll(files) {
  let failed = 0;
  for (const file of files) {
    try {
      console.log(await fetchOne(file));
    } catch (e) {
      failed += 1;
      console.error(`FAILED  ${e.message ?? e}`);
    }
  }
  process.exit(failed ? 1 : 0);
}
