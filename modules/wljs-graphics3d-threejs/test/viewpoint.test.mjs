import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import test from 'node:test';

const source = readFileSync(new URL('../src/kernel.js', import.meta.url), 'utf8');
const section = (start, end) => {
  const first = source.indexOf(start);
  const last = source.indexOf(end, first);
  assert.ok(first >= 0 && last > first, `Missing renderer section: ${start}`);
  return source.slice(first, last);
};

// Run the renderer's actual option parsing and camera placement without WebGL.
const AsyncFunction = Object.getPrototypeOf(async function () {}).constructor;
const placeCamera = new AsyncFunction('options', 'bbox', 'NumericArrayObject', `
  const interpretate = async value => value;
  const env = {}, g3d = {};
  ${section('const graphics3DViewPoint =', 'core.Graphics3D =')}
  ${section('const viewPoint =', 'if (options.Axes)')}
  let position = viewPoint.slice(), updates = 0;
  const orthoCamera = {position: {fromArray(value) { position = value; }}};
  const controls = {update() { updates++; }};
  ${section('if (explicitViewPoint) {', 'if (envcopy.camera.isOrthographicCamera)')}
  return {position, updates};
`);

class Packed {
  static Q(value) { return value instanceof Packed; }
  constructor(value) { this.value = value; }
  normal() { return this.value; }
}

const cube = {min: {x: -.5, y: .5, z: -.5}, max: {x: .5, y: 1.5, z: .5}};

test('all six outward normals face the camera without an offset or y reversal', async () => {
  const normals = [[0, 0, 1], [1, 0, 0], [0, 1, 0], [-1, 0, 0], [0, 0, -1], [0, -1, 0]];
  const expected = [[0, 2, 0], [1, 1, 0], [0, 1, -1], [-1, 1, 0], [0, 0, 0], [0, 1, 1]];
  for (const [i, normal] of normals.entries()) {
    const result = await placeCamera({ViewPoint: normal}, cube, Packed);
    assert.deepEqual(result, {position: expected[i], updates: 1});
  }
});

test('explicit viewpoints use the rendered box center and longest side as scale', async () => {
  const bounds = {min: {x: -1, y: -2, z: -3}, max: {x: 3, y: 4, z: 5}};
  const point = Object.freeze([1, 2, 3]);
  assert.deepEqual((await placeCamera({ViewPoint: point}, bounds, Packed)).position, [9, 25, -15]);
  assert.deepEqual((await placeCamera({ViewPoint: new Packed(point)}, bounds, Packed)).position, [9, 25, -15]);
  assert.deepEqual(point, [1, 2, 3]);
});

test('omitted, Automatic and invalid viewpoints preserve the legacy camera', async () => {
  for (const options of [{}, ...['Automatic', null, [1, 2], [1, 2, 3, 4], [1, Infinity, 3], [NaN, 0, 1]].map(ViewPoint => ({ViewPoint}))]) {
    assert.deepEqual(await placeCamera(options, cube, Packed), {position: [-40, 20, 30], updates: 0});
  }
});

test('point-sized bounds retain a finite explicit camera position', async () => {
  const point = {x: 2, y: 3, z: 4};
  assert.deepEqual((await placeCamera({ViewPoint: [1, 2, 3]}, {min: point, max: point}, Packed)).position, [3, 6, 2]);
});
