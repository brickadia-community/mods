// Writes a world with ground for walkers to cross: rough ground, stairs, logs, and a wall with a roof.
// Usage: node gen_world.mjs <brs-js folder> <out.brdb>
import { rmSync } from 'node:fs';
import { resolve } from 'node:path';
import { pathToFileURL } from 'node:url';

const [libDir, out] = process.argv.slice(2);
if (!libDir || !out) {
  console.error('usage: node gen_world.mjs <brs-js folder> <out.brdb>');
  process.exit(1);
}
const { Brdb, World, bundleDependency, brdb } = await import(pathToFileURL(resolve(libDir, 'dist/dist.mjs')).href);
const dep = bundleDependency ?? brdb.bundleDependency;
rmSync(out, { force: true });
const w = new World();
const box = (x, y, z, hx, hy, hz, color, asset = 'PB_DefaultBrick', rotation = 0) =>
  w.addBrick({ asset, position: [x, y, z + hz], size: [hx, hy, hz], color, rotation });
// the same every time
let seed = 7;
const rnd = () => (seed = (seed * 16807) % 2147483647) / 2147483647;
const GRAYS = [[118, 122, 126], [136, 138, 140], [98, 104, 110], [150, 146, 136]];
// rough ground to the east
for (let i = 0; i < 18; i++)
  for (let j = -8; j <= 8; j++)
    box(400 + i * 60, j * 60, 0, 30, 30, 2 * (1 + Math.floor(rnd() * 14)), GRAYS[Math.floor(rnd() * 4)]);
// stairs to the north, up and down
for (let i = 0; i < 21; i++) box(0, 400 + i * 60, 0, 300, 30, 6 * (1 + Math.min(i, 20 - i)), [170, 120, 70]);
// logs to the west
for (let i = 0; i < 9; i++) box(-400 - i * 130, 0, 0, 10, 400, 4 * (1 + (i % 4)), [120, 78, 44]);
// to the south, a wall with a roof that sticks out: up the wall, along under the roof, around its edge, over the
// top, and down behind
box(0, -900, 0, 400, 40, 300, [150, 146, 136]);
box(0, -700, 600, 400, 240, 20, [98, 104, 110]);
const db = await Brdb.openOrCreate(out);
db.writePending('IK Walkers', w.toPendingFs({
  bundle: { name: 'IK Walkers', description: 'Ground for walkers', dependencies: [dep('base', '>=0.4.0'), dep('lib_ik', '>=0.1.0')] },
}));
db.close();
console.log('wrote', out);
