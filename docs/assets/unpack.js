// The "Unpack a mod" page: reads a .brz in the browser with brs-js, lists its
// files, previews text files and builds a .zip to download. Nothing leaves the
// reader's computer.
// brs-js from npm, pinned, through the jsDelivr CDN.
import { brdb } from 'https://cdn.jsdelivr.net/npm/brs-js@4.0.5/dist/dist.mjs';

const root = document.getElementById('brz-unpack');
const drop = root.querySelector('.brz-drop');
const input = root.querySelector('input[type=file]');
const status = root.querySelector('.brz-status');
const result = root.querySelector('.brz-result');
const title = root.querySelector('.brz-title');
const download = root.querySelector('.brz-download');
const tbody = root.querySelector('tbody');
const preview = root.querySelector('.brz-preview');
const previewName = root.querySelector('.brz-preview-name');
const previewText = root.querySelector('.brz-preview-text');
const card = root.querySelector('.brz-card');
const icon = root.querySelector('.brz-icon');
const screenshot = root.querySelector('.brz-screenshot');
const nameEl = root.querySelector('.brz-name');
const metaEl = root.querySelector('.brz-meta');
const authorsEl = root.querySelector('.brz-authors');
const descriptionEl = root.querySelector('.brz-description');
const depsEl = root.querySelector('.brz-deps');

const MAX_INPUT = 256 * 1024 * 1024;
const MAX_PREVIEW = 512 * 1024;
const TEXT_EXT = /\.(luau|lua|json|md|txt|ini|csv|cfg|toml|ya?ml)$/i;

let urls = [];

const IMAGE_TYPES = { '.jpg': 'image/jpeg', '.jpeg': 'image/jpeg', '.png': 'image/png', '.webp': 'image/webp' };

// The first of `names` (case-insensitive, at the archive root or in Meta/)
// that the archive holds, as [path, bytes].
function findFile(byLower, names) {
  for (const name of names) {
    for (const path of [name, `meta/${name}`]) {
      const hit = byLower.get(path);
      if (hit) return hit;
    }
  }
  return null;
}

function showImage(img, entry) {
  img.hidden = true;
  img.removeAttribute('src');
  if (!entry) return false;
  const ext = entry[0].slice(entry[0].lastIndexOf('.')).toLowerCase();
  const url = URL.createObjectURL(new Blob([entry[1]], { type: IMAGE_TYPES[ext] ?? 'image/jpeg' }));
  urls.push(url);
  img.onload = () => { img.hidden = false; };
  img.onerror = () => { img.hidden = true; };
  img.src = url;
  return true;
}

// Shows what bundle.json says about the archive. Every value comes from the
// file, so it goes in as text, never as HTML.
function showBundle(json, byLower) {
  const isMod = json.type === 'Mod';
  nameEl.textContent = json.name || json.modId || '(no name)';
  const meta = [];
  if (isMod && json.modId) meta.push(`Mod id ${json.modId}`);
  else if (json.type) meta.push(json.type);
  if (json.version) meta.push(`version ${json.version}`);
  if (json.updatedAt || json.createdAt) meta.push(`updated ${String(json.updatedAt || json.createdAt).split('-')[0].replaceAll('.', '-')}`);
  metaEl.textContent = meta.join(' \u00b7 ');

  const authors = (Array.isArray(json.authors) ? json.authors : [])
    .map(a => (typeof a === 'string' ? a : a?.name))
    .filter(n => typeof n === 'string' && n !== '');
  authorsEl.textContent = authors.length ? `By ${authors.join(', ')}` : '';
  authorsEl.hidden = authors.length === 0;

  const description = typeof json.description === 'string' ? json.description.replace(/\r\n/g, '\n').trim() : '';
  descriptionEl.textContent = description;
  descriptionEl.hidden = description === '';

  const deps = (Array.isArray(json.dependencies) ? json.dependencies : [])
    .map(d => {
      if (!d || typeof d.modId !== 'string') return null;
      const parts = [d.modId];
      if (typeof d.version === 'string' && d.version) parts.push(d.version);
      if (typeof d.type === 'string' && d.type !== 'Required') parts.push(`(${d.type.toLowerCase()})`);
      return parts.join(' ');
    })
    .filter(Boolean);
  depsEl.textContent = deps.length ? `Needs: ${deps.join(', ')}` : '';
  depsEl.hidden = deps.length === 0;

  const iconFile = findFile(byLower, ['icon.jpg', 'icon.png', 'thumbnail.png', 'thumbnail.jpg']);
  const shotFile = findFile(byLower, ['screenshot.jpg', 'screenshot.png']);
  // With no icon, the screenshot stands in, cropped square like the game does.
  showImage(icon, iconFile ?? shotFile);
  showImage(screenshot, shotFile);
  card.hidden = false;
}

function setStatus(text, isError = false) {
  status.textContent = text;
  status.classList.toggle('brz-error', isError);
}

function formatSize(n) {
  if (n < 1024) return `${n} B`;
  if (n < 1024 * 1024) return `${(n / 1024).toFixed(1)} KiB`;
  return `${(n / 1024 / 1024).toFixed(1)} MiB`;
}

// The same checks as tools/brz.mjs: a path must stay inside the zip's folder
// and be a name every system can store.
const RESERVED = /^(con|prn|aux|nul|com[0-9]|lpt[0-9])(\..*)?$/i;
function pathProblem(path) {
  for (const part of path.split('/')) {
    if (part === '' || part === '.' || part === '..') return 'an empty or relative folder name';
    if (/[\\:*?"<>|\x00-\x1f]/.test(part)) return 'a character file names can’t hold';
    if (RESERVED.test(part) || /[. ]$/.test(part)) return 'a name Windows can’t store';
  }
  return null;
}

// ZIP (stored, no compression) with UTF-8 names.
const CRC_TABLE = (() => {
  const t = new Uint32Array(256);
  for (let n = 0; n < 256; n++) {
    let c = n;
    for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
    t[n] = c >>> 0;
  }
  return t;
})();

function crc32(bytes) {
  let c = 0xffffffff;
  for (let i = 0; i < bytes.length; i++) c = CRC_TABLE[(c ^ bytes[i]) & 0xff] ^ (c >>> 8);
  return (c ^ 0xffffffff) >>> 0;
}

function makeZip(entries) {
  const now = new Date();
  const time = (now.getHours() << 11) | (now.getMinutes() << 5) | (now.getSeconds() >> 1);
  const date = ((now.getFullYear() - 1980) << 9) | ((now.getMonth() + 1) << 5) | now.getDate();
  const encoder = new TextEncoder();
  const parts = [];
  const central = [];
  let offset = 0;

  for (const [name, data] of entries) {
    const nameBytes = encoder.encode(name);
    const crc = crc32(data);
    const local = new DataView(new ArrayBuffer(30));
    local.setUint32(0, 0x04034b50, true);
    local.setUint16(4, 20, true); // version needed
    local.setUint16(6, 0x0800, true); // UTF-8 names
    local.setUint16(8, 0, true); // stored
    local.setUint16(10, time, true);
    local.setUint16(12, date, true);
    local.setUint32(14, crc, true);
    local.setUint32(18, data.length, true);
    local.setUint32(22, data.length, true);
    local.setUint16(26, nameBytes.length, true);
    parts.push(new Uint8Array(local.buffer), nameBytes, data);

    const entry = new DataView(new ArrayBuffer(46));
    entry.setUint32(0, 0x02014b50, true);
    entry.setUint16(4, 20, true); // version made by
    entry.setUint16(6, 20, true);
    entry.setUint16(8, 0x0800, true);
    entry.setUint16(10, 0, true);
    entry.setUint16(12, time, true);
    entry.setUint16(14, date, true);
    entry.setUint32(16, crc, true);
    entry.setUint32(20, data.length, true);
    entry.setUint32(24, data.length, true);
    entry.setUint16(28, nameBytes.length, true);
    entry.setUint32(42, offset, true);
    central.push(new Uint8Array(entry.buffer), nameBytes);

    offset += 30 + nameBytes.length + data.length;
  }

  const centralSize = central.reduce((n, p) => n + p.length, 0);
  const end = new DataView(new ArrayBuffer(22));
  end.setUint32(0, 0x06054b50, true);
  end.setUint16(8, entries.length, true);
  end.setUint16(10, entries.length, true);
  end.setUint32(12, centralSize, true);
  end.setUint32(16, offset, true);
  return new Blob([...parts, ...central, new Uint8Array(end.buffer)], { type: 'application/zip' });
}

function showPreview(path, data) {
  previewName.textContent = path;
  if (data.length > MAX_PREVIEW) {
    previewText.textContent = `(${formatSize(data.length)}: too big to preview; it's in the zip)`;
  } else {
    try {
      previewText.textContent = new TextDecoder('utf-8', { fatal: true }).decode(data);
    } catch {
      previewText.textContent = '(not text)';
    }
  }
  preview.hidden = false;
}

async function open(file) {
  result.hidden = true;
  preview.hidden = true;
  card.hidden = true;
  screenshot.hidden = true;
  tbody.replaceChildren();
  for (const url of urls) URL.revokeObjectURL(url);
  urls = [];

  if (file.size > MAX_INPUT) {
    setStatus(`${file.name} is ${formatSize(file.size)}; this page reads files up to ${formatSize(MAX_INPUT)}.`, true);
    return;
  }
  setStatus(`Reading ${file.name}…`);

  let reader;
  let entries;
  try {
    reader = brdb.BrzReader.from(new Uint8Array(await file.arrayBuffer()));
    entries = reader.listPaths().map(path => [path, reader.readFile(path)]);
  } catch (err) {
    setStatus(`${file.name} isn't a readable .brz file (${err.message}).`, true);
    return;
  }

  const seen = new Map();
  for (const [path] of entries) {
    const problem = pathProblem(path);
    if (problem) {
      setStatus(`Refusing ${file.name}: the path ${JSON.stringify(path)} has ${problem}.`, true);
      return;
    }
    const key = path.toLowerCase();
    if (seen.has(key)) {
      setStatus(`Refusing ${file.name}: ${seen.get(key)} and ${path} differ only in case.`, true);
      return;
    }
    seen.set(key, path);
  }

  const base = file.name.replace(/\.brz$/i, '') || 'mod';
  const byLower = new Map(entries.map(entry => [entry[0].toLowerCase(), entry]));
  let kind = 'It has no bundle.json, so it may be a world or prefab rather than a mod.';
  const bundle = byLower.get('bundle.json') ?? byLower.get('meta/bundle.json');
  if (bundle) {
    try {
      const json = JSON.parse(new TextDecoder().decode(bundle[1]).replace(/^\ufeff/, ''));
      kind = json.type === 'Mod' ? '' : `It's a ${json.type ?? 'bundle'}, not a mod.`;
      showBundle(json, byLower);
    } catch {
      kind = 'Its bundle.json is not valid JSON.';
    }
  }

  const total = entries.reduce((n, [, data]) => n + data.length, 0);
  title.textContent = `${file.name}: ${entries.length} files, ${formatSize(total)}. ${kind}`.trim();
  for (const [path, data] of entries) {
    const row = document.createElement('tr');
    const nameCell = document.createElement('td');
    const sizeCell = document.createElement('td');
    if (TEXT_EXT.test(path) || path === 'bundle.json') {
      const link = document.createElement('a');
      link.href = '#';
      link.textContent = path;
      link.addEventListener('click', ev => {
        ev.preventDefault();
        showPreview(path, data);
      });
      nameCell.append(link);
    } else {
      nameCell.textContent = path;
    }
    sizeCell.textContent = formatSize(data.length);
    sizeCell.className = 'brz-size';
    row.append(nameCell, sizeCell);
    tbody.append(row);
  }

  const zipUrl = URL.createObjectURL(makeZip(entries.map(([path, data]) => [`${base}/${path}`, data])));
  urls.push(zipUrl);
  download.href = zipUrl;
  download.download = `${base}.zip`;
  download.textContent = `Download ${base}.zip`;
  result.hidden = false;
  setStatus('');
}

input.addEventListener('change', () => {
  if (input.files[0]) open(input.files[0]);
  input.value = '';
});
drop.addEventListener('click', () => input.click());
drop.addEventListener('keydown', ev => {
  if (ev.key === 'Enter' || ev.key === ' ') {
    ev.preventDefault();
    input.click();
  }
});
for (const name of ['dragenter', 'dragover']) {
  drop.addEventListener(name, ev => {
    ev.preventDefault();
    drop.classList.add('brz-over');
  });
}
for (const name of ['dragleave', 'drop']) {
  drop.addEventListener(name, () => drop.classList.remove('brz-over'));
}
drop.addEventListener('drop', ev => {
  ev.preventDefault();
  const file = ev.dataTransfer.files[0];
  if (file) open(file);
});
