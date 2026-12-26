// Writes the prefabs of the robots. Sizes are half sizes in grid units: 10 is a stud, 4 a plate.
// Usage: node gen_assets.mjs <brs-js folder> <assets/prefabs folder>
import { mkdirSync, writeFileSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';

const [libDir, outDir] = process.argv.slice(2);
if (!libDir || !outDir) {
  console.error('usage: node gen_assets.mjs <brs-js folder> <output folder>');
  process.exit(1);
}
const { World, brdb } = await import(pathToFileURL(resolve(libDir, 'dist/dist.mjs')).href);
// The gates of this mod. Their inputs are all at their defaults, so the file has no data for them.
const [WALKER, LEG] = ['lib_ik-walker', 'lib_ik-leg'];
for (const type of [WALKER, LEG]) brdb.COMPONENT_TYPE_STRUCTS.set(type, 'None');
const SEAT = 'Component_Internal_Seat';
const KEYS = 'Component_Internal_InputSplitter';
const SPIN = 'BrickComponentType_Exec_Entity_SetAngularVelocity';
// The two kinds of joints that the legs can have.
const SERVO = {
  asset: 'B_Joint_Ball_Servo',
  type: 'BrickComponentType_Internal_Joint_Ball_Servo',
  data: { Power: 5000, ActiveDamping: 100 },
};
const RIGID = {
  asset: 'B_Joint_Ball_Rigid',
  type: 'BrickComponentType_Internal_Joint_Ball_Rigid',
  data: { SmoothTime: 0.05, InterpMode: 2 },
};
// A joint is 10 by 10 by 8, and its ball is 2 from its middle, the way that it faces. What it holds starts at the ball.
// For each way that one can face: its number, that way, and the turn of a joint.
const HALF = Math.SQRT1_2;
const BALL = 2;
// half of the cube that each half of a leg starts with
const CUBE = 5;
const AHEAD = { direction: 0, way: [1, 0, 0], turn: { X: -HALF, Y: 0, Z: -HALF, W: 0 } };
const RIGHT = { direction: 2, way: [0, 1, 0], turn: { X: -0.5, Y: -0.5, Z: -0.5, W: 0.5 } };
const LEFT = { direction: 3, way: [0, -1, 0], turn: { X: 0.5, Y: -0.5, Z: 0.5, W: 0.5 } };
mkdirSync(outDir, { recursive: true });
// What keeps a robot from walking, in red over its gate. server/gates.luau puts the same on other gates.
const FONTS = [{ type: 'BrickFontDescriptor', name: 'RobotoMono' }];
const ERRORS = {
  type: 'Component_TextDisplay',
  data: {
    Text: '',
    Font: 0,
    LineHeight: 6,
    Anchor: { X: 0.5, Y: 1 },
    Offset: { X: 0, Y: 48, Z: 0 },
    Color: { R: 255, G: 40, B: 40, A: 255 },
    OutlineWidth: 4,
    Billboard: 1,
    Material: 0,
  },
};

const DARK = [44, 47, 54];
const GRAY = [128, 128, 128];
// Limbs don't touch the ground or each other: the script puts them where they go.
const LIMB = { player: true, weapon: true, interaction: true, physics: false };

// The same numbers are in server/shape.luau: change both.
export const THIGH = 80;
export const SHIN = 120;
export const HIPS = [[45, 36], [0, 36], [-45, 36], [45, -36], [0, -36], [-45, -36]];
export const SMALL_THIGH = 46;
export const SMALL_SHIN = 66;
export const SMALL_HIPS = [[15, 26], [-15, 26], [15, -26], [-15, -26]];
export const TWO_THIGH = 50;
export const TWO_SHIN = 56;
export const TWO_HIPS = [[0, 26], [0, -26]];

// A turn to the side and then down, as a quaternion.
const both = (side, down) => {
  const [a, b, c, d] = [Math.sin(side / 2), Math.cos(side / 2), Math.sin(down / 2), Math.cos(down / 2)];
  return { X: -a * c, Y: b * c, Z: a * d, W: b * d };
};

// a, and then back by b
const less = (b, a) => {
  const [x, y, z, w] = [-b.X, -b.Y, -b.Z, b.W];
  return {
    X: w * a.X + x * a.W + y * a.Z - z * a.Y,
    Y: w * a.Y - x * a.Z + y * a.W + z * a.X,
    Z: w * a.Z + x * a.Y - y * a.X + z * a.W,
    W: w * a.W - x * a.X - y * a.Y - z * a.Z,
  };
};

class Robot {
  constructor(material) {
    this.material = material;
    this.w = new World();
    this.boxes = new Map();
  }
  // The game leaves out a brick that overlaps another in its grid, so refuse to write one.
  keep(grid, at, half) {
    if (![...at, ...half].every(Number.isInteger)) throw new Error(`a brick at ${at} isn't on whole units`);
    const list = this.boxes.get(grid) ?? [];
    if (list.some(b => [0, 1, 2].every(k => Math.abs(b.at[k] - at[k]) < b.half[k] + half[k])))
      throw new Error(`a brick at ${at} overlaps another`);
    this.boxes.set(grid, [...list, { at, half }]);
  }
  box(grid, at, half, color, o = {}) {
    this.keep(grid, at, half);
    const exact = half[0] % 5 === 0 && half[1] % 5 === 0 && half[2] % 2 === 0;
    return this.w.addBrick(
      {
        asset: o.asset ?? (exact ? 'PB_DefaultTile' : 'PB_DefaultMicroBrick'),
        size: o.asset?.startsWith('B_') ? undefined : half,
        position: at,
        color,
        material: o.material ?? this.material,
        indestructible: true,
        rotation: o.rotation,
        direction: o.direction,
        visibility: o.visibility,
        collision: o.collision ?? LIMB,
        components: o.components,
      },
      grid
    );
  }
  // a cylinder along an axis; half is half its length
  roll(grid, axis, at, r, half, color, material = this.material) {
    this.keep(grid, at, { x: [half, r, r], y: [r, half, r], z: [r, r, half] }[axis]);
    this.w.addBrick(
      {
        asset: 'PB_DefaultPole',
        size: [r, r, half],
        position: at,
        color,
        material,
        indestructible: true,
        direction: { x: 0, y: 2, z: 4 }[axis],
        collision: LIMB,
      },
      grid
    );
  }
  // A grid without any brick that physics can touch collides with all that is around its bricks instead.
  // So each half of a leg has a hidden one, behind its cube, where nothing gets to it.
  core(grid, at) {
    this.box(grid, at, [1, 1, 1], DARK, {
      visibility: false,
      collision: { player: false, weapon: false, interaction: false, physics: true },
    });
  }
  // A ball joint that faces a way, with its ball at a point of a grid, and the new grid that it holds, which starts
  // at the ball with a cube with studs on all sides, for a Socket or anything else to go on. The game takes the Sockets
  // themselves away once a joint is attached. turned is how that stands in the world, and turn is how it stands on the first grid.
  hold(grid, { asset, type, data }, face, at, world, turned, turn, collision) {
    const half = face.way.map(v => (v ? 4 : 5));
    const joint = this.box(
      grid,
      at.map((v, k) => v - face.way[k] * BALL),
      half,
      GRAY,
      { asset, direction: face.direction, collision, components: [{ type, data }] }
    );
    const part = this.w.addBrickGrid({
      location: { X: world[0], Y: world[1], Z: world[2] },
      rotation: turned,
    });
    this.w.addJoint(joint, part, { rotation: less(face.turn, turn) });
    this.box(part, [CUBE, 0, 0], [CUBE, CUBE, CUBE], GRAY, { asset: 'PB_DefaultStudded' });
    this.core(part, [-1, 0, 0]);
    this.joint = joint;
    return part;
  }
}

// Where the prefab is placed goes by a box: the footprint of the body, from the ground that the robot stands on,
// ride below its middle, up to the top of its chair. The game keeps the middle of that box at 0, so the parts are
// moved up by raise.
const TOP = 36;
const raise = ride => (ride - TOP) / 2;
const bounds = ([x, y], ride) => {
  const pivot = { center: { x: 0, y: 0, z: 0 }, halfExtent: { x, y, z: (TOP + ride) / 2 } };
  return {
    pivots: {
      bottomStudsPivot: pivot,
      studsExpandedPivot: pivot,
      topStudsPivot: pivot,
      boundsPivot: pivot,
      bottomStudsDirection: 'Z_Negative',
      topStudsDirection: 'Z_Positive',
      bBottomStudsValid: true,
      bTopStudsValid: true,
    },
    addedGlobalGridOffset: { x: 0, y: 0, z: 0 },
    bIsPhysicsGrid: false,
    bFreezePhysicsGrid: false,
    bFreezeGlobalGrid: false,
    bIsMicrochipPrefab: false,
  };
};
const save = (robot, prefab, file, name) => {
  const bytes = robot.w.toBrz({ bundle: { name }, prefab, externalAssets: FONTS });
  writeFileSync(join(outDir, file), bytes);
  console.log(`${file} ${bytes.length}`);
};
// Plain gray robots for others to build on: one brick with a chair, legs of one tube for each half, and the
// gates that make it walk on top. half is the half size of the brick, and the seat is that far behind its
// middle. gates are where the Leg gates are, and front is how far ahead the other two are. ride is how high the
// middle of the body is when it stands, an even number, about as in server/shape.luau. With upright,
// the feet are under the hips and the knees point ahead. Each is written once for each kind of joint.
const TUBE = 4;
// where it starts, after the cube
const START = 2 * CUBE;
const build = ({ half, seat, thigh, shin, hips, gates, front, ride, upright }, kind, file, name) => {
  const p = new Robot('BMC_Plastic');
  const wire = (from, type, port, to, toType, toPort) =>
    p.w.addWire(
      { brick: from, component_type: type, port },
      { brick: to, component_type: toType, port: toPort }
    );
  const gate = (at, size, asset, types, rotation = 0) =>
    p.box(body, [...at, 16], [...size, 2], GRAY, {
      asset,
      rotation,
      components: types.map(type => (typeof type === 'string' ? { type, data: {} } : type)),
    });
  const up = raise(ride);
  const body = p.w.addBrickGrid({ location: { X: 0, Y: 0, Z: up } });
  p.box(body, [0, 0, 8], [...half, 6], GRAY, { asset: 'PB_DefaultBrick' });
  // the mouse steers, and A and D are free to go sideways
  const chair = p.box(body, [-seat, 0, 25], [10, 10, 11], GRAY, {
    asset: 'B_Seat',
    rotation: 3,
    collision: { player: true, weapon: true, interaction: true, physics: false },
    components: [{ type: SEAT, data: { SeatMode: 3, AirStrafeControl: 0 } }],
  });
  // side by side before the chair, the wires going to the right
  const pressed = gate([front, -5], [5, 5], 'B_1x1_Gate_SeatControlSplitter', [KEYS]);
  const walker = gate([front, 5], [8, 5], 'lib_ik:walker_gate', [WALKER, SPIN, ERRORS]);
  wire(walker, WALKER, 'Error', walker, ERRORS.type, 'Text');
  wire(chair, SEAT, 'SittingCharacter', pressed, KEYS, 'Character');
  for (const [from, to] of [
    ['InputForward', 'Forward'],
    ['InputRoll', 'Strafe'],
    ['InputRight', 'Turn'],
    ['InputYaw', 'MouseTurn'],
    ['InputPitch', 'MouseTilt'],
    ['InputUp', 'Up'],
    ['bPressedC', 'Sprint'],
  ])
    wire(pressed, KEYS, from, walker, WALKER, to);
  const wide = [0, 1].map(k => Math.max(...hips.map(hip => Math.abs(hip[k]))));
  hips.forEach(([x, y], i) => {
    // away from the body, the way that its foot is when it stands
    const yaw = Math.atan2(y / wide[1], x / wide[0]);
    // it stands: the foot is on the ground, that far from the hip along the ground and down
    const [far, deep] = [upright ? 0 : (thigh + shin) * 0.57, ride + 8];
    const way = upright ? 0 : yaw;
    const reach = Math.hypot(far, deep);
    const first = Math.atan2(deep, far) - Math.acos((thigh ** 2 + reach ** 2 - shin ** 2) / (2 * thigh * reach));
    const [dx, dz] = [thigh * Math.cos(first), thigh * Math.sin(first)];
    const second = Math.atan2(deep - dz, far - dx);
    const [turned, bent, turn] = [both(way, first), both(way, second), both(0, second - first)];
    const out = [x + dx * Math.cos(way), y + dx * Math.sin(way), 8 - dz + up];
    // the chassis has no other brick that physics can touch
    const solid = { ...LIMB, physics: true };
    const upper = p.hold(body, kind, y > 0 ? RIGHT : LEFT, [x, y, 8], [x, y, 8 + up], turned, turned, solid);
    const hip = p.joint;
    // up to the joint of the lower half, which faces on along the tube
    const long = thigh - BALL - 4;
    p.roll(upper, 'x', [(long + START) / 2, 0, 0], TUBE, (long - START) / 2, GRAY);
    const lower = p.hold(upper, kind, AHEAD, [thigh, 0, 0], out, bent, turn, LIMB);
    const knee = p.joint;
    p.roll(lower, 'x', [(shin + START) / 2, 0, 0], TUBE, (shin - START) / 2, GRAY);
    // its outputs face out
    const leg = gate(gates[i], [5, 5], 'lib_ik:leg_gate', [LEG], y > 0 ? 0 : 2);
    wire(walker, WALKER, 'Legs', leg, LEG, 'Walker');
    wire(leg, LEG, 'Hip', hip, kind.type, 'TargetRotation');
    wire(leg, LEG, 'Knee', knee, kind.type, 'TargetRotation');
  });
  save(p, bounds(half, ride), file, name);
};
const plain = (shape, file, name) => {
  build(shape, SERVO, `${file}.brz`, name);
  build(shape, RIGID, `${file}_rigid.brz`, `${name} (Rigid)`);
};
plain(
  {
    half: [50, 30],
    seat: 10,
    thigh: THIGH,
    shin: SHIN,
    hips: HIPS,
    gates: HIPS.map(([x, y]) => [x, Math.sign(y) * 25]),
    front: 15,
    ride: 66,
  },
  'walker',
  'IK Walker - 6 Legs'
);
plain(
  {
    half: [20, 20],
    seat: 8,
    thigh: SMALL_THIGH,
    shin: SMALL_SHIN,
    hips: SMALL_HIPS,
    gates: SMALL_HIPS.map(([x, y]) => [Math.sign(x) * 15, Math.sign(y) * 15]),
    front: 11,
    ride: 38,
  },
  'small',
  'IK Walker - 4 Legs'
);
plain(
  {
    half: [20, 20],
    seat: 8,
    thigh: TWO_THIGH,
    shin: TWO_SHIN,
    hips: TWO_HIPS,
    gates: TWO_HIPS.map(([, y]) => [0, Math.sign(y) * 15]),
    front: 11,
    ride: 82,
    upright: true,
  },
  'biped',
  'IK Walker - 2 Legs'
);
