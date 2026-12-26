// Runs sql's test suites on a running game or server through its remote console. See
// tests/README.md for the setup. Node 18 or later; the SQLite oracle needs Python 3 with
// SQLite 3.43 or later.
//
//   node mods/sql/tests/run.mjs <suite> [corpus ...] [options]
//
// Suites:
//   gen [corpus ...]        rebuild the corpora with SQLite's answers into .cache/tests/sql/
//   engine [corpus ...]     run corpora through the Lua API, in memory, in Map Vars and in
//                           SQL Table Storage bricks, and diff them against SQLite
//                           (--mode memory|mapvar|component for one; --compressed to store
//                           every table's pages compressed, which needs lib_pack)
//   core                    the hand-written checks: docs examples, regressions, regex cases
//   gates [corpus ...]      run corpora through the four query gates, compared with the Lua API
//                           and with a SQL Trigger gate on each table
//   client [corpus ...]     the same through the client test mod (tests/client_mod), which
//                           uses sql from another mod; needs that mod installed and loaded
//   names                   SQL Quote Name and hostile table names through every row gate
//   outputs                 results no text field can hold, a burst of gates waiting for time,
//                           and a gate pulsed every tick beside another
//   tables                  SQL Table and SQL Database gate outputs, a large table read over
//                           ticks, results capped by size, foreign keys, SQL Trigger gates, and
//                           entries dropped for deleted gates
//   every-gate              place every gate, save the world, load it, compare, fire every gate
//   save                    1,000-row tables in Map Vars, save, load, compare
//   load-check <world>      load a world and count its wire and component failures
//   all                     engine, core, gates, names, outputs, tables, every-gate and save
//
// Options:
//   --name <name>           the instance's -RemoteConsoleName (omegga sets the folder name)
//   --port <n> --key-file <path> [--host <host>]   connect by port instead
//   --world <world>         reload this world first (every-gate and save need one; it must
//                           require sql, and regex and json to test those)
//   --show <n>              differences to print per corpus (default 5)
import { spawnSync } from 'node:child_process';
import { existsSync, mkdirSync, readFileSync, statSync, unlinkSync, writeFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { connect } from './console.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));
const ROOT = resolve(HERE, '../../..');
const CACHE = join(ROOT, '.cache', 'tests', 'sql');
const PYTHON = process.env.PYTHON ?? (process.platform === 'win32' ? 'python' : 'python3');

// Every generated corpus: its generator and arguments (schemas, statements, seed).
const CORPORA = {
  corpus: ['gen.py', ['20', '100', '1']],
  corpus_like: ['likegen.py', ['1']],
  corpus_regress: ['regress.py', []],
  corpus_s2: ['gen.py', ['20', '100', '2']],
  corpus_s3: ['gen.py', ['20', '100', '3']],
  corpus_s4: ['gen.py', ['20', '100', '4']],
  corpus_s5: ['gen.py', ['20', '100', '5']],
  corpus_s6: ['gen.py', ['20', '100', '6']],
  corpus_s7: ['gen.py', ['20', '100', '7']],
  corpus_json: ['json_gen.py', ['20', '150', '7']],
  corpus_json2: ['json_gen.py', ['20', '150', '8']],
  corpus_subq: ['subquery_gen.py', ['6', '110', '1']],
  corpus_subq2: ['subquery_gen.py', ['6', '110', '2']],
  corpus_with: ['with_gen.py', ['6', '40', '1']],
  corpus_with2: ['with_gen.py', ['6', '40', '2']],
  corpus_write: ['write_gen.py', ['6', '60', '1']],
  corpus_write2: ['write_gen.py', ['6', '60', '2']],
  corpus_math: ['math_gen.py', ['1']],
  corpus_date: ['date_gen.py', ['1']],
  corpus_date2: ['date_gen.py', ['2', 'XYZ-05:30', '+05:30']],
  corpus_date3: ['date_gen.py', ['3', 'XYZ+08', '-08:00']],
  corpus_jedit: ['json_edit_gen.py', ['8', '120', '1']],
  corpus_jedit2: ['json_edit_gen.py', ['8', '120', '2']],
  corpus_compound: ['compound_gen.py', ['6', '70', '1']],
  corpus_compound2: ['compound_gen.py', ['6', '70', '2']],
  corpus_tx: ['tx_gen.py', ['8', '55', '1']],
  corpus_tx2: ['tx_gen.py', ['8', '55', '2']],
  corpus_alias: ['alias_gen.py', ['6', '50', '1']],
  corpus_alias2: ['alias_gen.py', ['6', '50', '2']],
  corpus_check: ['check_gen.py', ['8', '150', '1']],
  corpus_check2: ['check_gen.py', ['8', '150', '2']],
  corpus_fk: ['fk_gen.py', ['8', '150', '1']],
  corpus_fk2: ['fk_gen.py', ['8', '150', '2']],
  corpus_fk_act: ['fk_act_gen.py', ['8', '150', '1']],
  corpus_fk_act2: ['fk_act_gen.py', ['8', '150', '2']],
  corpus_in: ['in_gen.py', ['6', '220', '1']],
  corpus_in2: ['in_gen.py', ['6', '220', '2']],
  corpus_trig: ['trig_gen.py', ['8', '250', '1']],
  corpus_trig2: ['trig_gen.py', ['8', '250', '2']],
  corpus_conflict: ['conflict_gen.py', ['12', '150', '1']],
  corpus_conflict2: ['conflict_gen.py', ['12', '150', '2']],
  corpus_mixed: ['mixed_gen.py', ['8', '220', '1']],
  corpus_mixed2: ['mixed_gen.py', ['8', '220', '2']],
};
// The corpora whose errors must also have SQLite's message, for the SQLite messages that
// match each pattern.
const ALIAS_MESSAGES = '^(misuse of (aliased )?aggregate|no such column|ambiguous column name|'
  + 'aggregate functions are not allowed|\\w+ (ORDER|GROUP) BY term out of range)';
const CHECK_MESSAGES = '^((CHECK|NOT NULL|UNIQUE) constraint failed|no such (column|function)|misuse of aggregate'
  + '|\\w+ prohibited in CHECK|non-deterministic use|error in (table|index)|cannot store|wrong number of arguments)';
const KEY_MESSAGES = '^((FOREIGN KEY|CHECK|NOT NULL) constraint failed|foreign key (mismatch|on)|number of columns in foreign'
  + '|unknown column|Cannot add a REFERENCES|error in table)';
const ACTION_MESSAGES = '^((FOREIGN KEY|CHECK|NOT NULL|UNIQUE) constraint failed|foreign key (mismatch|on)|too many levels of'
  + '|table .* already exists|no such table)';
const IN_MESSAGES = '^(integer overflow|(FOREIGN KEY|UNIQUE) constraint failed)';
const CONFLICT_MESSAGES = '^(CHECK|NOT NULL|UNIQUE) constraint failed';
const CORPUS_MESSAGES = {
  corpus_regress: '^(too many terms in|unrecognized token|variable number must be|too many SQL variables|'
    + '(UNIQUE|NOT NULL|CHECK) constraint failed|misuse of aliased aggregate|\\w+ ORDER BY term)',
  corpus_tx: '^(cannot (start|commit|rollback)|no such savepoint)',
  corpus_tx2: '^(cannot (start|commit|rollback)|no such savepoint)',
  corpus_alias: ALIAS_MESSAGES,
  corpus_alias2: ALIAS_MESSAGES,
  corpus_check: CHECK_MESSAGES,
  corpus_check2: CHECK_MESSAGES,
  corpus_fk: KEY_MESSAGES,
  corpus_fk2: KEY_MESSAGES,
  corpus_fk_act: ACTION_MESSAGES,
  corpus_fk_act2: ACTION_MESSAGES,
  corpus_in: IN_MESSAGES,
  corpus_in2: IN_MESSAGES,
  corpus_conflict: CONFLICT_MESSAGES,
  corpus_conflict2: CONFLICT_MESSAGES,
};
// The corpora whose messages have a second line of ours, which SQLite's don't.
const FIRST_LINE = ['corpus_fk', 'corpus_fk2', 'corpus_fk_act', 'corpus_fk_act2', 'corpus_in', 'corpus_in2'];
const ENGINE_DEFAULT = Object.keys(CORPORA);
// The corpora that need an optional mod, which engine skips when the world doesn't load it,
// and a statement that fails without each mod.
const CORPUS_NEEDS = {
  corpus_json: 'json', corpus_json2: 'json', corpus_jedit: 'json', corpus_jedit2: 'json',
  corpus_date: 'lib_datetime', corpus_date2: 'lib_datetime', corpus_date3: 'lib_datetime',
  corpus_check: 'lib_datetime', corpus_check2: 'lib_datetime',
};
const MOD_PROBES = { json: "SELECT json('1')", lib_datetime: "SELECT date('2024-01-01')", lib_pack: "SELECT compress('x')" };
// corpus_json2 is a second seed of corpus_json's generator: engine runs it, gates by name only
const GATES_DEFAULT = ['corpus', 'gates_cases', 'corpus_json'];

const args = process.argv.slice(2);
const opt = (name, fallback) => {
  const i = args.indexOf(`--${name}`);
  if (i < 0) return fallback;
  const v = args[i + 1];
  args.splice(i, 2);
  return v;
};
const conOpts = { name: opt('name'), port: Number(opt('port')) || undefined, keyFile: opt('key-file'), host: opt('host') };
const WORLD = opt('world');
const MODE = opt('mode');
const COMPRESSED = args.includes('--compressed');
if (COMPRESSED) args.splice(args.indexOf('--compressed'), 1);
const SHOW = Number(opt('show', '5'));
const [suite, ...names] = args;

const read = f => readFileSync(join(HERE, f), 'utf8');
const sleep = ms => new Promise(r => setTimeout(r, ms));
const PRELUDE = read('prelude.luau');
const MAX_REQUEST = 1024 * 1024 - 64;

let con = null;
async function lua(code) {
  if (Buffer.byteLength(code) > MAX_REQUEST) throw new Error(`script of ${Buffer.byteLength(code)} bytes is over the console's 1 MiB`);
  return con.eval(code);
}
// Runs a script with the prelude; an error comes back as text.
async function run(code) {
  try {
    return await lua(`${PRELUDE}\n${code}`);
  } catch (e) {
    return `error: ${e.message}`;
  }
}

const failed = text => String(text).startsWith('error: ');

// A corpus schema as a Luau chunk body, or null after the last one.
function corpusFile(name, i) {
  if (name === 'gates_cases') return i === 0 ? read('gates_cases.luau') : null;
  const f = join(CACHE, name, `corpus_${i}.luau`);
  return existsSync(f) ? readFileSync(f, 'utf8') : null;
}
function needCorpus(name) {
  if (name !== 'gates_cases' && !existsSync(join(CACHE, name, 'corpus_0.luau')))
    throw new Error(`${name} isn't built: run "node mods/sql/tests/run.mjs gen ${name}" first`);
}

function gen(list) {
  for (const name of list.length ? list : Object.keys(CORPORA)) {
    const [script, extra] = CORPORA[name] ?? [];
    if (!script) throw new Error(`unknown corpus ${name}`);
    const out = join(CACHE, name);
    mkdirSync(out, { recursive: true });
    const r = spawnSync(PYTHON, ['-I', join(HERE, 'oracle', script), out, ...extra], { encoding: 'utf8' });
    if (r.status !== 0) throw new Error(`${script} failed: ${r.stderr || r.error}`);
    console.log(`== gen ${name}: ${JSON.parse(readFileSync(join(out, 'corpus.json'), 'utf8')).reduce((n, s) => n + s.results.length, 0)} statements`);
  }
}

// Whether the world loads an optional mod, which sql's functions answer.
const loadedMods = {};
async function hasMod(mod) {
  loadedMods[mod] ??= String(await run(`return tostring((Database.memory():try("${MOD_PROBES[mod]}")))`)) === 'true';
  return loadedMods[mod];
}

async function engine(list) {
  const modes = MODE ? [MODE] : ['memory', 'mapvar', 'component'];
  const pack = COMPRESSED ? 'true' : 'false';
  const runner = read('corpus_run.luau');
  let bad = 0;
  if (COMPRESSED && !(await hasMod('lib_pack'))) {
    console.log("== engine --compressed\nskipped: it needs the lib_pack mod, which this world doesn't load");
    return 0;
  }
  for (const name of list.length ? list : ENGINE_DEFAULT) {
    needCorpus(name);
    const mod = CORPUS_NEEDS[name];
    if (mod && !(await hasMod(mod))) {
      console.log(`== ${name}\nskipped: it needs the ${mod} mod, which this world doesn't load`);
      continue;
    }
    for (const mode of modes) {
      const out = {};
      const notes = [];
      for (let i = 0; ; i++) {
        const corpus = corpusFile(name, i);
        if (corpus === null) break;
        const v = await run(`local MODE, SCHEMA, PACK = "${mode}", ${i}, ${pack}\nlocal CORPUS = function(NULL)\n${corpus}\nend\n${runner}`);
        try {
          out[i] = JSON.parse(v).results;
        } catch {
          notes.push(`schema ${i}: ${String(v).slice(0, 300)}`);
        }
      }
      const label = COMPRESSED ? `${mode} compressed` : mode;
      const resFile = join(CACHE, 'results', `${name}_${mode}${COMPRESSED ? '_z' : ''}.json`);
      mkdirSync(dirname(resFile), { recursive: true });
      writeFileSync(resFile, JSON.stringify(out));
      const messages = CORPUS_MESSAGES[name] ? ['--messages', CORPUS_MESSAGES[name]] : [];
      if (FIRST_LINE.includes(name)) messages.push('--first-line');
      const r = spawnSync(PYTHON, ['-I', join(HERE, 'oracle', 'compare.py'), join(CACHE, name, 'corpus.json'), resFile, '--show', String(SHOW), ...messages], { encoding: 'utf8' });
      if (r.status !== 0) bad++;
      console.log(`== ${name} ${label}\n${[...notes, (r.stdout || String(r.stderr)).trimEnd()].join('\n')}`);
    }
  }
  return bad;
}

async function core() {
  let bad = 0;
  for (const [title, file] of [['docs', 'docs.luau'], ['regress', 'regress.luau'], ['regex', 'regex.luau']]) {
    const v = String(await run(read(file)));
    const lines = v.split('\n');
    // docs prints "0 failures" and regress "<n> checks, 0 failures" when they pass; regex
    // prints "<n> of <n> regex cases pass"
    const passed = lines.some(l => l.startsWith('skipped: ')) || (title === 'regex'
      ? lines.some(l => { const m = /^(\d+) of (\d+) regex cases pass$/.exec(l); return m && m[1] === m[2]; })
      : lines.some(l => /^(\d+ checks, )?0 failures$/.test(l)));
    if (!passed) bad++;
    console.log(`== ${title}\n${v}`);
  }
  return bad;
}

// Drives a gate runner (gates_run.luau or client_run.luau) schema by schema; each run leaves
// its state in the global QA, read back every half second.
async function gateSuite(list, file, title, extra) {
  const driver = read(file);
  let bad = 0;
  for (const name of list.length ? list : GATES_DEFAULT) {
    needCorpus(name);
    const lines = [];
    let total = 0, ok = 0, ticks = 0, clientRuns = 0;
    const t0 = Date.now();
    for (let i = 0; ; i++) {
      const corpus = corpusFile(name, i);
      if (corpus === null) break;
      const all = name === 'gates_cases';
      const started = await run(`local SCHEMA = ${i}\nlocal ALL_KINDS = ${all}\nlocal CORPUS = function(NULL)\n${corpus}\nend\n${extra}\n${driver}`);
      if (started !== 'started') {
        lines.push(`schema ${i}: ${started}`);
        bad++;
        continue;
      }
      let st;
      // a schema that hasn't finished in ten minutes counts as failed
      for (let wait = 0; ; wait++) {
        if (wait >= 1200) {
          st = { ...st, done: false };
          break;
        }
        await sleep(500);
        st = JSON.parse(await lua(`return string.format('{"done":%s,"n":%d,"ok":%d,"ticks":%d,"maxTicks":%d,"cells":%d,"rowKeys":%d,"errs":%d,"pushes":%d,"values":%d,"fired":%d}', tostring(QA.done), QA.n, QA.ok, QA.ticks, QA.maxTicks, QA.cells, QA.rowKeys, QA.errs, QA.pushes or 0, QA.values or 0, QA.fired or 0)`));
        if (st.done) break;
      }
      const diffs = await lua('return table.concat(QA.diffs, "\\n")');
      if (file === 'client_run.luau') clientRuns += Number(await lua('return tostring(QA_CLIENT)'));
      if (!st.done) {
        lines.push(`schema ${i}: didn't finish (${st.n} statements so far)`);
        bad++;
        total += st.n;
        continue;
      }
      total += st.n;
      ok += st.ok;
      ticks += st.ticks;
      lines.push(`schema ${i}: ${st.n} statements, ${st.n - st.ok} differences, max ${st.maxTicks} ticks wait, ${st.cells} cells, ${st.rowKeys} row keys, ${st.errs} errors compared` + (file === 'gates_run.luau' ? `, ${st.pushes} Exec Out checks, ${st.values} Value cells, ${st.fired} times a SQL Trigger fired` : ''));
      if (diffs) lines.push(diffs.split('\n').slice(0, SHOW * 3).join('\n'));
    }
    if (file === 'client_run.luau') lines.push(`client statements: ${clientRuns}`);
    if (total !== ok) bad++;
    lines.push(`TOTAL ${name}: ${total} runs through ${title}: ${total - ok} differences (${ticks} ticks, ${Math.round((Date.now() - t0) / 1000)} s)`);
    console.log(`== ${title} ${name}\n${lines.join('\n')}`);
  }
  return bad;
}

async function waitWorld(world) {
  await sleep(3000);
  for (let i = 0; i < 120; i++) {
    try {
      const info = await con.info();
      if (info.state === 'world' && (!world || String(info.world ?? '').includes(world)) && (await lua('return "ready"')).includes('ready')) return;
    } catch {}
    await sleep(1000);
  }
  throw new Error(`world ${world} didn't load in two minutes`);
}
async function load(world) {
  await con.exec(`br.World.Load ${world}`);
  await waitWorld(world);
}
// Saves the world under a new name and waits until the file stops growing. The Worlds folder
// is found next to the log; for a server on another machine, wait a fixed time.
async function saveAs(world) {
  const info = await con.info();
  const file = join(dirname(dirname(String(info.log ?? ''))), 'Worlds', `${world}.brdb`);
  const local = info.log && existsSync(dirname(file));
  // the game won't save over an existing world, so drop this suite's own copy from a last run
  if (local && world.startsWith('sql_test_') && existsSync(file)) unlinkSync(file);
  const before = local && existsSync(file) ? statSync(file).mtimeMs : 0;
  await con.exec(`br.World.SaveAs ${world}`);
  if (!local) return sleep(20000);
  let size = -1;
  for (let i = 0; i < 120; i++) {
    await sleep(500);
    if (!existsSync(file) || statSync(file).mtimeMs === before) continue;
    const s = statSync(file).size;
    if (s && s === size) return;
    size = s;
  }
  throw new Error(`${file} wasn't saved`);
}

// Runs a script that checks over ticks and leaves its state in a global (NQ, OQ, TQ): a
// lib_helpers Test.checks counter (passed, failed and notes) with done set at the end.
async function tickSuite(title, file, global, seconds) {
  const started = await run(read(file));
  if (started !== 'started') return console.log(`== ${title}\n${started}`), 1;
  let done = false;
  for (let i = 0; i < seconds && !done; i++) {
    await sleep(1000);
    done = (await lua(`return tostring(${global}.done)`)) === 'true';
  }
  const res = await lua(`return string.format("%d checks, %d failures\\n", ${global}.passed + ${global}.failed, ${global}.failed) .. table.concat(${global}.notes, "\\n")`);
  console.log(`== ${title}\n${res}${done ? '' : `\ndidn't finish in ${seconds} seconds`}`);
  return done && /, 0 failures/.test(res) ? 0 : 1;
}
const namesSuite = () => tickSuite('names', 'names.luau', 'NQ', 240);
const outputsSuite = () => tickSuite('outputs', 'outputs.luau', 'OQ', 120);
const tablesSuite = () => tickSuite('tables', 'tables.luau', 'TQ', 360);

async function everyGate() {
  if (!WORLD) throw new Error('every-gate needs --world');
  const out = [`build: ${await run(read('every_gate_build.luau'))}`];
  await sleep(1000);
  const before = String(await run(read('every_gate_print.luau')));
  out.push(`BEFORE\n${before}`);
  await saveAs('sql_test_every_gate');
  await load('sql_test_every_gate');
  await sleep(1000);
  const after = await run(read('every_gate_print.luau'));
  out.push(`AFTER equal: ${before === after}`);
  if (before !== after) out.push(after);
  await run(read('every_gate_fire.luau'));
  await sleep(1500);
  const fired = String(await run(read('every_gate_out.luau')));
  out.push(`FIRED\n${fired}`);
  // each gate's line, with no error, and what the SQL Trigger gate fired and wrote
  const lines = fired.split('\n');
  const wrong = lines.filter(l => !/ err ''/.test(l) || / failed (?!false)/.test(l));
  const trigger = lines.find(l => l.startsWith('trigger '));
  if (!trigger || !/ fired \S*(insert|update)/.test(trigger) || !/ wrote \S/.test(trigger)) wrong.push('the SQL Trigger gate did nothing');
  if (wrong.length) out.push(`WRONG\n${wrong.join('\n')}`);
  console.log(`== every-gate\n${out.join('\n')}`);
  return before === after && !failed(before) && !wrong.length ? 0 : 1;
}

async function save() {
  if (!WORLD) throw new Error('save needs --world');
  const t0 = Date.now();
  const filled = await run(read('save_fill.luau'));
  const out = [`fill: ${filled} (${Date.now() - t0} ms)`];
  const before = await run(read('save_sum.luau'));
  out.push(`before: ${before}`);
  await saveAs('sql_test_save');
  await load('sql_test_save');
  const after = await run(read('save_sum.luau'));
  out.push(`after: ${after}`, `equal: ${before === after}`);
  console.log(`== save\n${out.join('\n')}`);
  return before === after && !failed(filled) && !failed(before) ? 0 : 1;
}

async function loadCheck(world) {
  if (!world) throw new Error('load-check needs a world name');
  const lines = [];
  const watch = await connect({ ...conOpts, allLog: true, log: l => lines.push(l) });
  try {
    await load(world);
    await sleep(2000);
  } finally {
    watch.close();
  }
  const count = re => lines.filter(l => re.test(l.message)).length;
  const wires = count(/Failed to connect wire/);
  const comps = count(/Failed to attach component/);
  const pkgs = lines.find(l => /Content packages in load order/.test(l.message));
  const errs = lines.filter(l => l.category === 'LogBRLuau' && l.verbosity <= 3).map(l => l.message.slice(0, 300));
  console.log(`== load-check ${world}\n${pkgs ? pkgs.message : 'no package line'}\n${wires} "Failed to connect wire", ${comps} "Failed to attach component", ${errs.length} Luau errors or warnings${errs.length ? '\n' + errs.join('\n') : ''}`);
  return wires + comps + errs.length ? 1 : 0;
}

async function main() {
  if (!suite || suite === 'help' || suite === '--help') {
    console.log(readFileSync(fileURLToPath(import.meta.url), 'utf8').split('\nimport ')[0].replace(/^\/\/ ?/gm, ''));
    return 0;
  }
  if (suite === 'gen') return gen(names), 0;
  con = await connect(conOpts);
  try {
    if (WORLD && suite !== 'load-check') await load(WORLD);
    const encode = `local ENCODE = (function()\n${read('client_mod/server/encode.luau')}\nend)()`;
    switch (suite) {
      case 'engine': return await engine(names);
      case 'core': return await core();
      case 'gates': return await gateSuite(names, 'gates_run.luau', 'the query gates', '');
      case 'client': return await gateSuite(names.length ? names : ['corpus'], 'client_run.luau', 'Query and Client gates', encode);
      case 'names': return await namesSuite();
      case 'outputs': return await outputsSuite();
      case 'tables': return await tablesSuite();
      case 'every-gate': return await everyGate();
      case 'save': return await save();
      case 'load-check': return await loadCheck(names[0]);
      case 'all': {
        let bad = (await engine([])) + (await core()) + (await gateSuite([], 'gates_run.luau', 'the query gates', '')) + (await namesSuite()) + (await outputsSuite());
        // tables needs room for 200 gates among the 256 of one owner, and the suites above leave some
        if (WORLD) await load(WORLD);
        bad += await tablesSuite();
        bad += await everyGate();
        await load(WORLD);
        bad += await save();
        return bad;
      }
      default: throw new Error(`unknown suite ${suite}; run with --help`);
    }
  } finally {
    con.close();
  }
}

main().then(
  bad => {
    if (suite && suite !== 'gen' && suite !== 'help') console.log(bad ? `${bad} failing` : 'all passed');
    process.exit(bad ? 1 : 0);
  },
  e => {
    console.error(e.message);
    process.exit(2);
  },
);
