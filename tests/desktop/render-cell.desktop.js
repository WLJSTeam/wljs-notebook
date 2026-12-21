import { test, expect } from './fixtures';

// A valid image must survive even when ordinary MCP text is truncated.
test.use({ desktopEnv: { MCP_TEXT_MAX_CHARS: '8' } });

test('render_cell is discoverable in read-only mode', async ({ desktop }) => {
  const { tools } = await desktop.client.listTools();
  expect(tools.map(tool => tool.name)).not.toContain('evaluate_cell');
  expect(tools.map(tool => tool.name)).not.toContain('kernel_abort');
  const render = tools.find(tool => tool.name === 'render_cell');
  expect(render.annotations.readOnlyHint).toBe(true);
  expect(render.inputSchema.required).toEqual(['Id']);
  expect(render.inputSchema.properties).toHaveProperty('MaxWidth');
});

test('render_cell captures an offscreen cell on the first call and respects MaxWidth', async ({ desktop, notebook }) => {
  const { page, cells } = notebook;
  const cell = cells.find(cell => cell.Type === 'Input');
  // Give the cell a recognizable background and stable geometry across displays.
  const frame = page.locator('.cframe').first();
  await frame.evaluate(el => Object.assign(el.style, {
    flex: 'none', width: '540px', height: '90px', backgroundColor: '#de4812',
  }));
  const render = async (args) => {
    const result = await desktop.callTool('render_cell', { Id: cell.Id, ...args });
    expect(result.isError, result.content[0]?.text).toBeFalsy();
    expect(result.structuredContent).toBeUndefined();
    expect(result.content).toHaveLength(1);
    const [image] = result.content;
    expect(image.type).toBe('image');
    expect(image.mimeType).toBe('image/png');
    expect(Buffer.from(image.data, 'base64').subarray(0, 8).toString('hex')).toBe('89504e470d0a1a0a');
    const dimensions = await page.evaluate(async data => {
      const img = new Image();
      img.src = 'data:image/png;base64,' + data;
      await img.decode();
      const ctx = document.createElement('canvas').getContext('2d');
      ctx.drawImage(img, 0, 0, 100, 100);
      const pixel = [...ctx.getImageData(50, 90, 1, 1).data];
      return { width: img.naturalWidth, height: img.naturalHeight, pixel };
    }, image.data);
    // Display color profiles can shift exact channel values. The orange patch
    // distinguishes this cell from a blank capture or a different window.
    const [red, green, blue, alpha] = dimensions.pixel;
    expect(red).toBeGreaterThan(170);
    expect(green).toBeLessThan(120);
    expect(blue).toBeLessThan(60);
    expect(alpha).toBe(255);
    return dimensions;
  };

  // Start with a different color filling the viewport, so a stale capture is detectable.
  await frame.evaluate(async el => {
    const scroller = el.closest('.ccontainer');
    const neighbor = document.createElement('div');
    Object.assign(neighbor.style, { height: '200vh', backgroundColor: '#006ac0' });
    scroller.prepend(neighbor);
    scroller.scrollTop = 0;
    await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
  });
  expect(await frame.evaluate(el => el.getBoundingClientRect().top)).toBeGreaterThanOrEqual(await page.evaluate(() => innerHeight));
  const native = await render({ MaxWidth: 10000 });
  expect(native.width).toBeGreaterThan(512);
  expect(native.width).toBeLessThan(10000);
  for (const [args, width] of [[{ MaxWidth: 128 }, 128], [{}, 512]]) {
    const image = await render(args);
    expect(image.width).toBe(width);
    expect(Math.abs(image.height - native.height * width / native.width)).toBeLessThanOrEqual(1);
  }
});

test('small PNGs keep their bytes and malformed PNGs report a tool error', async ({ desktop, notebook }) => {
  // Substitute only the output of the renderer capture in this test's window.
  // A fixed image makes byte-for-byte assertions independent of repaints.
  const capture = 'CoffeeLiqueur`Extensions`API`Internal`captureCell';
  const data = await notebook.page.evaluate(key => {
    const canvas = document.createElement('canvas');
    canvas.width = canvas.height = 8;
    const url = canvas.toDataURL('image/png');
    window.core[key] = () => url;
    return url.split(',')[1];
  }, capture);
  const args = { Id: notebook.cells[0].Id };
  const result = await desktop.callTool('render_cell', args);
  expect(result.content).toEqual([{ type: 'image', mimeType: 'image/png', data }]);

  await notebook.page.evaluate(key => { window.core[key] = () => 'data:image/png;base64,anVuaw=='; }, capture);
  const malformed = await desktop.callTool('render_cell', args);
  expect(malformed.isError).toBe(true);
  expect(malformed.content[0].text).toContain('Failed to read the captured PNG');
});

test('render_cell reports invalid arguments and missing cells as tool errors', async ({ desktop, notebook }) => {
  const invalid = await desktop.callTool('render_cell', { Id: notebook.cells[0].Id, MaxWidth: 0 });
  expect(invalid.isError).toBe(true);
  const missing = await desktop.callTool('render_cell', { Id: 'missing-cell' });
  expect(missing.isError).toBe(true);
  expect(missing.content[0].text).toContain('Cell not found');
});

test('a failed desktop capture reaches the client as a tool error', async ({ desktop, notebook }) => {
  // The backend still knows the cell id after its rendered frame disappears.
  await notebook.page.locator('.cframe').first().evaluate(frame => frame.remove());
  const result = await desktop.callTool('render_cell', { Id: notebook.cells[0].Id });
  expect(result.isError).toBe(true);
  expect(result.content[0].text).toContain('Could not capture the cell');
});
