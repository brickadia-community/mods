// A small client for the game's remote console (TCP, MessagePack frames): connect with the
// key, then run console commands and Luau scripts. Node 18 or later, no packages.
//
//   import { connect } from './console.mjs';
//   const con = await connect({ name: 'my-server' });   // or { port, keyFile } / { port, key }
//   console.log(await con.eval('return 1 + 1'));        // '2'
//   await con.exec('br.World.Load my_world');
//   con.close();
import { createHmac } from 'node:crypto';
import { existsSync, readdirSync, readFileSync } from 'node:fs';
import { createConnection } from 'node:net';
import { homedir } from 'node:os';
import { join } from 'node:path';

// MessagePack: the subset the console uses (maps, arrays, strings, binary, integers,
// floats, booleans and nil)
function encode(value) {
  const parts = [];
  const put = v => {
    if (v === null || v === undefined) parts.push(Buffer.from([0xc0]));
    else if (v === true || v === false) parts.push(Buffer.from([v ? 0xc3 : 0xc2]));
    else if (typeof v === 'number') {
      if (!Number.isInteger(v)) {
        const b = Buffer.alloc(9);
        b[0] = 0xcb;
        b.writeDoubleBE(v, 1);
        parts.push(b);
      } else if (v >= 0 && v < 128) parts.push(Buffer.from([v]));
      else {
        const b = Buffer.alloc(9);
        b[0] = 0xd3;
        b.writeBigInt64BE(BigInt(v), 1);
        parts.push(b);
      }
    } else if (typeof v === 'string') {
      const s = Buffer.from(v, 'utf8');
      const h = Buffer.alloc(5);
      h[0] = 0xdb;
      h.writeUInt32BE(s.length, 1);
      parts.push(h, s);
    } else if (Buffer.isBuffer(v)) {
      const h = Buffer.alloc(5);
      h[0] = 0xc6;
      h.writeUInt32BE(v.length, 1);
      parts.push(h, v);
    } else if (typeof v === 'object') {
      const keys = Object.keys(v).filter(k => v[k] !== undefined);
      const h = Buffer.alloc(5);
      h[0] = 0xdf;
      h.writeUInt32BE(keys.length, 1);
      parts.push(h);
      for (const k of keys) {
        put(k);
        put(v[k]);
      }
    } else throw new Error(`can't encode ${typeof v}`);
  };
  put(value);
  return Buffer.concat(parts);
}

function decode(buf) {
  let i = 0;
  const str = n => {
    const s = buf.toString('utf8', i, i + n);
    i += n;
    return s;
  };
  const bin = n => {
    const b = buf.subarray(i, i + n);
    i += n;
    return b;
  };
  const map = n => {
    const o = {};
    for (let k = 0; k < n; k++) {
      const key = get();
      o[key] = get();
    }
    return o;
  };
  const arr = n => {
    const a = [];
    for (let k = 0; k < n; k++) a.push(get());
    return a;
  };
  const get = () => {
    const t = buf[i++];
    if (t < 0x80) return t;
    if (t >= 0xe0) return t - 0x100;
    if ((t & 0xf0) === 0x80) return map(t & 0x0f);
    if ((t & 0xf0) === 0x90) return arr(t & 0x0f);
    if ((t & 0xe0) === 0xa0) return str(t & 0x1f);
    let v;
    switch (t) {
      case 0xc0: return null;
      case 0xc2: return false;
      case 0xc3: return true;
      case 0xc4: v = buf[i]; i += 1; return bin(v);
      case 0xc5: v = buf.readUInt16BE(i); i += 2; return bin(v);
      case 0xc6: v = buf.readUInt32BE(i); i += 4; return bin(v);
      case 0xca: v = buf.readFloatBE(i); i += 4; return v;
      case 0xcb: v = buf.readDoubleBE(i); i += 8; return v;
      case 0xcc: v = buf[i]; i += 1; return v;
      case 0xcd: v = buf.readUInt16BE(i); i += 2; return v;
      case 0xce: v = buf.readUInt32BE(i); i += 4; return v;
      case 0xcf: v = Number(buf.readBigUInt64BE(i)); i += 8; return v;
      case 0xd0: v = buf.readInt8(i); i += 1; return v;
      case 0xd1: v = buf.readInt16BE(i); i += 2; return v;
      case 0xd2: v = buf.readInt32BE(i); i += 4; return v;
      case 0xd3: v = Number(buf.readBigInt64BE(i)); i += 8; return v;
      case 0xd9: v = buf[i]; i += 1; return str(v);
      case 0xda: v = buf.readUInt16BE(i); i += 2; return str(v);
      case 0xdb: v = buf.readUInt32BE(i); i += 4; return str(v);
      case 0xdc: v = buf.readUInt16BE(i); i += 2; return arr(v);
      case 0xdd: v = buf.readUInt32BE(i); i += 4; return arr(v);
      case 0xde: v = buf.readUInt16BE(i); i += 2; return map(v);
      case 0xdf: v = buf.readUInt32BE(i); i += 4; return map(v);
      default: throw new Error(`unsupported MessagePack type 0x${t.toString(16)}`);
    }
  };
  return get();
}

function frame(type, payload) {
  const body = encode(payload);
  const out = Buffer.alloc(5 + body.length);
  out.writeUInt32LE(body.length + 1, 0);
  out[4] = type.charCodeAt(0);
  body.copy(out, 5);
  return out;
}

function recordDir() {
  if (process.platform === 'win32')
    return join(process.env.LOCALAPPDATA ?? join(homedir(), 'AppData', 'Local'), 'Brickadia', 'RemoteConsole', 'instances');
  return join(homedir(), '.config', 'Epic', 'Brickadia', 'RemoteConsole', 'instances');
}

function alive(pid) {
  try {
    process.kill(pid, 0);
    return true;
  } catch (e) {
    return e.code === 'EPERM';
  }
}

// The running instances on this machine, from their instance records.
export function instances() {
  const dir = recordDir();
  if (!existsSync(dir)) return [];
  const out = [];
  for (const f of readdirSync(dir).filter(f => f.endsWith('.txt'))) {
    const text = readFileSync(join(dir, f), 'utf8');
    if (!text.endsWith('\n')) continue;
    const rec = {};
    for (const line of text.split('\n')) {
      const eq = line.indexOf('=');
      if (eq > 0) rec[line.slice(0, eq)] = line.slice(eq + 1).replace(/\r$/, '');
    }
    rec.pid = Number(rec.pid);
    rec.port = Number(rec.port);
    if (rec.pid && rec.port && alive(rec.pid)) out.push(rec);
  }
  return out;
}

// Connects and authenticates. opts: { name } picks a local instance by its
// -RemoteConsoleName; or { port, keyFile } or { port, key }, with { host } for another
// machine (default 127.0.0.1). opts.log(line) gets log lines: those of this tool's requests,
// or with opts.allLog every new line ({ line, category, verbosity, message }).
export async function connect(opts = {}) {
  let { host = '127.0.0.1', port, key, keyFile } = opts;
  if (!port) {
    const all = instances();
    const found = opts.name ? all.filter(r => r.name === opts.name) : all;
    if (found.length !== 1)
      throw new Error(
        found.length
          ? `${found.length} instances match; pass --name or --port (${found.map(r => `${r.name || '-'}:${r.port}`).join(', ')})`
          : `no running instance${opts.name ? ` named ${opts.name}` : ''} with the remote console`,
      );
    port = found[0].port;
    keyFile ??= found[0].keyfile || undefined;
  }
  if (!key) {
    if (!keyFile) throw new Error('no key: pass a key file');
    key = readFileSync(keyFile, 'utf8').trim();
  }
  const sock = createConnection({ host, port });
  let pending = Buffer.alloc(0);
  const waiting = new Map();
  let nextId = 1;
  let onFrame = null;
  let failed = null;
  const fail = e => {
    failed = e;
    for (const w of waiting.values()) w.reject(e);
    waiting.clear();
    onFrame?.(null);
  };
  sock.on('error', fail);
  sock.on('close', () => fail(new Error('remote console closed the connection')));
  sock.on('data', chunk => {
    pending = Buffer.concat([pending, chunk]);
    while (pending.length >= 4) {
      const size = pending.readUInt32LE(0);
      if (pending.length < 4 + size) break;
      const type = String.fromCharCode(pending[4]);
      const payload = decode(pending.subarray(5, 4 + size));
      pending = pending.subarray(4 + size);
      if (type === 'A') {
        const w = waiting.get(payload.request);
        waiting.delete(payload.request);
        w?.resolve(payload);
      } else if (type === 'L') opts.log?.(payload);
      else onFrame?.({ type, payload });
    }
  });
  const next = () =>
    new Promise((resolve, reject) => {
      if (failed) return reject(failed);
      onFrame = f => {
        onFrame = null;
        f ? resolve(f) : reject(failed);
      };
    });
  const hello = await next();
  if (hello.type !== 'H' || hello.payload.version !== 4) throw new Error('not a remote console, or a different version');
  const digest = createHmac('sha256', Buffer.from(key, 'utf8')).update(hello.payload.nonce).digest();
  const verdict = next();
  sock.write(frame('K', { digest, log_start: opts.allLog ? 1 : 3 }));
  if (!(await verdict).payload.accepted) throw new Error('remote console refused the key');

  const request = (verb, text) =>
    new Promise((resolve, reject) => {
      if (failed) return reject(failed);
      const id = nextId++;
      waiting.set(id, { resolve, reject });
      sock.write(frame('R', { request: id, verb, text }));
    });
  const STATUS = ['Ok', 'Failed', 'Unknown verb', 'Unavailable'];
  return {
    // Runs Luau; resolves with what it printed and returned, rejects with its error.
    async eval(code) {
      const a = await request('eval', code);
      if (a.status !== 0) throw new Error(`eval ${STATUS[a.status] ?? a.status}: ${a.value}`);
      return a.value;
    },
    // Runs a console command.
    async exec(command) {
      const a = await request('exec', command);
      if (a.status !== 0) throw new Error(`exec ${STATUS[a.status] ?? a.status}: ${a.value}`);
      return a.value;
    },
    async info() {
      return (await request('info')).value;
    },
    close() {
      sock.end();
    },
  };
}
