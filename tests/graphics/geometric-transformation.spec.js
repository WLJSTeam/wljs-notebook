import {test, expect} from '@playwright/test';
import {readFileSync} from 'node:fs';
import path from 'node:path';

// Exercise the actual renderer and D3 in an SVG DOM, without a notebook server.
const source = readFileSync(path.resolve('modules/wljs-graphics-d3/src/kernel.js'), 'utf8');
const transforms = source.slice(source.indexOf('  g2d.Rotate ='), source.indexOf('  g2d.Translate ='));
const sharedPath = path.resolve('modules/wljs-sharedlib-d3/dist');
const shared = readFileSync(path.join(sharedPath, 'kernel.js'), 'utf8');
const d3Source = readFileSync(path.join(sharedPath, shared.match(/self\["d3"\] = await import\('(.+?)'\)/)[1]), 'utf8');

test.beforeEach(async ({page}) => {
  await page.setContent('<svg width="800" height="600"></svg>');
  await page.evaluate(async ({transforms, d3Source}) => {
    const url = URL.createObjectURL(new Blob([d3Source], {type: 'text/javascript'}));
    const d3 = await import(url);
    URL.revokeObjectURL(url);
    d3.selection.prototype.maybeTransitionTween = function(type, duration, name, tween) {
      return type ? this.transition().ease(type).duration(duration).attrTween(name, tween)
        : this.attr(name, tween()(1));
    };
    class NumericArrayObject {
      constructor(value) { this.value = value; }
      normal() { return this.value; }
      static Q(value) { return value instanceof NumericArrayObject; }
    }
    const g2d = {};
    let rendered = 0, disposed = 0;
    const primitive = async (env) => {
      rendered++;
      env.svg.append('path').attr('d', `M${env.xAxis(0)},${env.yAxis(0)} L${env.xAxis(1)},${env.yAxis(0)} L${env.xAxis(1)},${env.yAxis(1)} Z`);
      if (env.global) env.global.stack[rendered] = {dispose() { disposed++; }};
    };
    const interpretate = async (value, env) => typeof value === 'function' ? value(env) : value;
    new Function('g2d', 'd3', 'NumericArrayObject', 'interpretate', transforms)(g2d, d3, NumericArrayObject, interpretate);
    const makeEnv = (sx = 80, sy = -80) => ({
      svg: d3.select('svg'), xAxis: x => 170 + sx * x, yAxis: y => 230 + sy * y,
      local: {}, global: {stack: {}}
    });
    const render = async (data, env = makeEnv(), content = primitive) => {
      await g2d.GeometricTransformation([content, data], env);
      return env;
    };
    const groups = env => Array.from(env.local.group.node().children);
    const point = (group, env, x, y) => {
      const p = new DOMPoint(env.xAxis(x), env.yAxis(y)).matrixTransform(group.getCTM());
      return [(p.x - env.xAxis(0)) / (env.xAxis(1) - env.xAxis(0)), (p.y - env.yAxis(0)) / (env.yAxis(1) - env.yAxis(0))];
    };
    window.fixture = {g2d, d3, NumericArrayObject, makeEnv, render, groups, point, primitive, counts: () => ({rendered, disposed})};
  }, {transforms, d3Source});
});

const closePoint = (actual, expected) => actual.forEach((value, i) => expect(value).toBeCloseTo(expected[i], 5));

test('issue 548: positive rotation fixes the origin and agrees with Rotate', async ({page}) => {
  const result = await page.evaluate(async () => {
    const {render, makeEnv, groups, point, g2d, primitive} = fixture;
    const c = Math.cos(Math.PI / 6), s = Math.sin(Math.PI / 6);
    const env = await render([[[c, -s], [s, c]], [0, 0]]);
    const rotated = makeEnv();
    await g2d.Rotate([primitive, Math.PI / 6, [0, 0]], rotated);
    const group = groups(env)[0];
    return {origin: point(group, env, 0, 0), tip: point(group, env, 1, 0), corner: point(group, env, 1, 1), rotate: point(rotated.local.group.node(), rotated, 1, 1)};
  });
  closePoint(result.origin, [0, 0]);
  closePoint(result.tip, [Math.sqrt(3) / 2, 0.5]);
  closePoint(result.corner, [(Math.sqrt(3) - 1) / 2, (Math.sqrt(3) + 1) / 2]);
  closePoint(result.corner, result.rotate);
});

test('explicit rotation center and unequal plot scales', async ({page}) => {
  const result = await page.evaluate(async () => {
    const {render, makeEnv, groups, point} = fixture;
    // Quarter turn about {2,3}: v = center - M.center = {5,1}.
    const env = await render([[[0, -1], [1, 0]], [5, 1]], makeEnv(120, -40));
    return [point(groups(env)[0], env, 2, 3), point(groups(env)[0], env, 3, 3)];
  });
  closePoint(result[0], [2, 3]);
  closePoint(result[1], [2, 4]);
});

test('linear, affine, homogeneous, reflection and singular matrices', async ({page}) => {
  const results = await page.evaluate(async () => {
    const {render, groups, point} = fixture;
    const data = [ [[1, 2], [3, 4]], [[[1, 2], [3, 4]], [5, -2]], [[1, 2, 5], [3, 4, -2], [0, 0, 1]], [[-1, 0], [0, 1]], [[0, 0], [0, 2]] ];
    return Promise.all(data.map(async matrix => {
      const env = await render(matrix);
      return point(groups(env)[0], env, 2, 3);
    }));
  });
  [[8, 18], [13, 16], [13, 16], [-2, 3], [0, 6]].forEach((expected, i) => closePoint(results[i], expected));
});

test('transform lists work with zero, one, two, three and four copies', async ({page}) => {
  const results = await page.evaluate(async () => {
    const {render, groups, point} = fixture;
    const results = [];
    for (let count = 0; count <= 4; count++) {
      const env = await render(Array.from({length: count}, (_, i) => [[[1, 0], [0, 1]], [i, 2 * i]]));
      results.push(groups(env).map(group => point(group, env, 0, 0)));
    }
    // Two linear matrices must not be mistaken for {matrix, translation}.
    const env = await render([[[1, 0], [0, 1]], [[2, 0], [0, 2]]]);
    results.push(groups(env).map(group => point(group, env, 1, 1)));
    return results;
  });
  for (let count = 0; count <= 4; count++) {
    expect(results[count]).toHaveLength(count);
    results[count].forEach((point, i) => closePoint(point, [i, 2 * i]));
  }
  closePoint(results[5][0], [1, 1]);
  closePoint(results[5][1], [2, 2]);
});

test('packed and shared transform data remain unchanged across renders', async ({page}) => {
  const result = await page.evaluate(async () => {
    const {render, groups, point, NumericArrayObject} = fixture;
    const matrix = Object.freeze([Object.freeze([0, -1]), Object.freeze([1, 0])]);
    const offset = Object.freeze([2, 3]);
    const data = Object.freeze([matrix, offset]);
    const results = [];
    for (const value of [data, data, new NumericArrayObject(data), [new NumericArrayObject(matrix), new NumericArrayObject(offset)]]) {
      const env = await render(value);
      results.push(point(groups(env)[0], env, 1, 0));
    }
    return {data, results};
  });
  expect(result.data).toEqual([[[0, -1], [1, 0]], [2, 3]]);
  result.results.forEach(point => closePoint(point, [2, 4]));
});

test('bounding-box anchors and nested transformations', async ({page}) => {
  const result = await page.evaluate(async () => {
    const {render, makeEnv, groups, point, g2d, primitive} = fixture;
    const center = await render([[[2, 0], [0, 2]], 'Center']);
    const corner = await render([[[2, 0], [0, 2]], ['Left', 'Top']]);
    let inner;
    const outer = await render([[[0, -1], [1, 0]], [0, 0]], makeEnv(), async env => {
      inner = {...env, local: {}};
      await g2d.GeometricTransformation([primitive, [[[1, 0], [0, 1]], [2, 0]]], inner);
    });
    return [point(groups(center)[0], center, .5, .5), point(groups(corner)[0], corner, 0, 1), point(groups(inner)[0], outer, 1, 0)];
  });
  closePoint(result[0], [.5, .5]);
  closePoint(result[1], [0, 1]);
  closePoint(result[2], [0, 3]);
});

test('dynamic updates preserve children, transition matrices and dispose only on destroy', async ({page}) => {
  const result = await page.evaluate(async () => {
    const {render, groups, point, g2d, primitive, counts, d3} = fixture;
    const identity = [[1, 0], [0, 1]];
    const env = await render([[identity, [0, 0]], [identity, [0, 0]], [identity, [0, 0]]]);
    const original = groups(env);
    env.method = 'update';
    await g2d.GeometricTransformation.update([primitive, [[identity, [1, 0]], [identity, [2, 0]], [identity, [3, 0]]]], env);
    const positions = groups(env).map(group => point(group, env, 0, 0));
    env.transitionType = d3.easeLinear;
    env.transitionDuration = 20;
    await g2d.GeometricTransformation.update([primitive, [[identity, [4, 5]], [identity, [5, 6]], [identity, [6, 7]]]], env);
    await new Promise(resolve => setTimeout(resolve, 70));
    d3.timerFlush();
    const transitioned = point(groups(env)[0], env, 0, 0);
    const sameNodes = groups(env).every((group, i) => group === original[i]);
    const updatedCounts = counts();
    g2d.GeometricTransformation.destroy([], env);
    return {sameNodes, positions, updatedCounts, transitioned, counts: counts(), remaining: document.querySelectorAll('svg > g').length};
  });
  expect(result.sameNodes).toBe(true);
  result.positions.forEach((point, i) => closePoint(point, [i + 1, 0]));
  expect(result.updatedCounts).toEqual({rendered: 3, disposed: 0});
  closePoint(result.transitioned, [4, 5]);
  expect(result.counts).toEqual({rendered: 3, disposed: 3});
  expect(result.remaining).toBe(0);
});

test('updates reject structure changes before changing any children or transforms', async ({page}) => {
  const results = await page.evaluate(async () => {
    const {render, groups, g2d, primitive, counts} = fixture;
    const m = [[1, 0], [0, 1]], affine = [m, [0, 0]];
    const cases = [
      [m, [[1, 0, 0], [0, 1, 0], [0, 0, 1]]],
      [m, affine],
      [affine, m],
      [m, [[1, 0, 0], [0, 1]]],
      [[affine], [affine, affine]],
      [[affine, affine], [affine]],
      [[affine, affine], [[m, [4, 5]], m]],
      [[affine, affine], [[affine, affine]]],
      [affine, [affine]],
      [[], [affine]],
      [[affine], []]
    ];
    const results = [];
    for (const [initial, changed] of cases) {
      const env = await render(initial);
      const original = groups(env), html = env.local.group.node().outerHTML, before = counts();
      let message;
      try {
        await g2d.GeometricTransformation.update([primitive, changed], env);
      } catch (error) {
        message = error.message;
      }
      results.push({message, sameDOM: env.local.group.node().outerHTML === html,
        sameNodes: groups(env).every((group, i) => group === original[i]),
        sameCounts: JSON.stringify(counts()) === JSON.stringify(before)});
      // A rejected update must not replace the initial structure or poison later updates.
      await g2d.GeometricTransformation.update([primitive, initial], env);
      g2d.GeometricTransformation.destroy([], env);
    }
    return results;
  });
  for (const result of results) {
    expect(result.message).toMatch(/matrix shape and number of transforms must match the initial value/);
    expect(result.sameDOM).toBe(true);
    expect(result.sameNodes).toBe(true);
    expect(result.sameCounts).toBe(true);
  }
});

test('same-shape updates accept new coefficients and packed arrays', async ({page}) => {
  const result = await page.evaluate(async () => {
    const {render, groups, point, g2d, primitive, NumericArrayObject, counts} = fixture;
    const env = await render([[1, 0], [0, 1]]);
    const original = groups(env)[0];
    await g2d.GeometricTransformation.update([primitive, new NumericArrayObject([[0, -1], [1, 0]])], env);
    const rotated = point(groups(env)[0], env, 1, 0);
    await g2d.GeometricTransformation.update([primitive, [[2, 0], [0, 3]]], env);
    return {rotated, scaled: point(groups(env)[0], env, 1, 1), sameNode: groups(env)[0] === original, counts: counts()};
  });
  closePoint(result.rotated, [0, 1]);
  closePoint(result.scaled, [2, 3]);
  expect(result.sameNode).toBe(true);
  expect(result.counts).toEqual({rendered: 1, disposed: 0});
});

test('interpreter lifecycle updates symbolic anchors and destroys virtual primitives', async ({page}) => {
  await page.addScriptTag({content: readFileSync(path.resolve('Packages/WLJS/dist/interpreter.js'), 'utf8')});
  await page.addScriptTag({content: readFileSync(path.resolve('Packages/WLJS/src/core.js'), 'utf8')});
  const anchors = source.slice(source.indexOf('  g2d.Center ='), source.indexOf('  g2d.Degree ='));
  const result = await page.evaluate(async ({transforms, anchors}) => {
    const {d3, makeEnv, point, groups} = fixture;
    const g2d = {};
    new Function('g2d', 'd3', 'NumericArrayObject', 'interpretate', transforms + anchors)(g2d, d3, window.NumericArrayObject, window.interpretate);
    let destroyed = 0;
    g2d.TestShape = async (args, env) => {
      env.local.path = env.svg.append('path').attr('d', `M${env.xAxis(0)},${env.yAxis(0)} L${env.xAxis(1)},${env.yAxis(0)} L${env.xAxis(1)},${env.yAxis(1)} Z`);
    };
    g2d.TestShape.virtual = true;
    g2d.TestShape.destroy = (args, env) => { destroyed++; env.local.path.remove(); };
    const env = {...makeEnv(), context: [g2d, core]};
    const expression = ['GeometricTransformation', ['TestShape'], ['List', ['List', ['List', 2, 0], ['List', 0, 2]], 'Center']];
    await interpretate(expression, env);
    const root = Object.values(env.global.stack)[0];
    await root.update();
    const center = point(groups(root.env)[0], root.env, .5, .5);
    root.dispose();
    return {center, destroyed, remaining: document.querySelectorAll('svg path').length};
  }, {transforms, anchors});
  closePoint(result.center, [.5, .5]);
  expect(result.destroyed).toBe(1);
  expect(result.remaining).toBe(0);
});

test('TransformationFunction interprets matrices in a transform list and supports updates', async ({page}) => {
  await page.addScriptTag({content: readFileSync(path.resolve('Packages/WLJS/dist/interpreter.js'), 'utf8')});
  await page.addScriptTag({content: readFileSync(path.resolve('Packages/WLJS/src/core.js'), 'utf8')});
  const result = await page.evaluate(async transforms => {
    const {d3, makeEnv, point, groups} = fixture;
    const g2d = {};
    new Function('g2d', 'd3', 'NumericArrayObject', 'interpretate', transforms)(g2d, d3, window.NumericArrayObject, window.interpretate);
    g2d.TestShape = async (args, env) => {
      env.svg.append('path').attr('d', `M${env.xAxis(0)},${env.yAxis(0)} L${env.xAxis(1)},${env.yAxis(0)}`);
    };
    const list = value => Array.isArray(value) ? ['List', ...value.map(list)] : value;
    const wrap = matrix => ['TransformationFunction', list(matrix)];
    const c = Math.SQRT1_2;
    const data = ['List',
      list([[[1, 0], [0, 1]], [0, 0]]),
      wrap([[c, -c, 0], [c, c, 0], [0, 0, 1]]),
      wrap([[.5, 0, 2], [0, 1.5, 0], [0, 0, 1]])
    ];
    const env = {...makeEnv(), context: [g2d, core]};
    await interpretate(['GeometricTransformation', ['TestShape'], data], env);
    const root = Object.values(env.global.stack)[0];
    const originals = groups(root.env);
    const initial = originals.map(group => point(group, root.env, 1, 1));
    data[3] = wrap([[2, 0, 3], [0, .5, 1], [0, 0, 1]]);
    await root.update();
    const updated = point(groups(root.env)[2], root.env, 1, 1);
    // A packed homogeneous matrix must work through the same wrapper and update path.
    data[3] = ['TransformationFunction', new window.NumericArrayObject(new Float64Array([1, 0, 4, 0, 1, 2, 0, 0, 1]), [3, 3])];
    await root.update();
    const packed = point(groups(root.env)[2], root.env, 1, 1);
    const sameNodes = groups(root.env).every((group, i) => group === originals[i]);
    root.dispose();
    return {initial, updated, packed, sameNodes};
  }, transforms);
  closePoint(result.initial[0], [1, 1]);
  closePoint(result.initial[1], [0, Math.SQRT2]);
  closePoint(result.initial[2], [2.5, 1.5]);
  closePoint(result.updated, [5, 1.5]);
  closePoint(result.packed, [5, 3]);
  expect(result.sameNodes).toBe(true);
});
