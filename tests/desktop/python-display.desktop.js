import { test, expect } from './fixtures';

// Single-pixel fixtures let the renderer verify both image formats.
const png = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAAAAAA6fptVAAAACklEQVR42mOoBwAAgQCAfhwpxwAAAABJRU5ErkJggg==';
const jpeg = '/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHRofHh0aHBwgJC4nICIsIxwcKDcpLDAxNDQ0Hyc5PTgyPC4zNDL/wAALCAABAAEBAREA/8QAFAABAAAAAAAAAAAAAAAAAAAAAf/EABQQAQAAAAAAAAAAAAAAAAAAAAD/2gAIAQEAAD8AH//Z';

test.use({ desktopEnv: { WL_READ_ONLY: '0' } });

test('Python display routes ordered MIME output to notebook cells', async ({ desktop, notebook }) => {
  const call = async (name, args) => {
    const response = await desktop.callTool(name, args);
    expect(response.isError, response.content[0]?.text).toBeFalsy();
    return response.structuredContent.result;
  };

  const Cell = notebook.cells.find(cell => cell.Type === 'Input').Id;
  await expect.poll(async () => (await call('list_kernels')).length, { timeout: 60_000 }).toBeGreaterThan(0);
  await call('set_cell_lines', { Cell, From: 1, To: 1, Content: String.raw`.py
print("before <plot>")
class Formula:
    def _repr_latex_(self):
        return r"$$x^2$$"
display(Formula())
display({"image/svg+xml": "<svg></svg>"}, raw=True)
display({"text/html": "<b>Hello</b>"}, raw=True)
display({"text/markdown": "**bold**"}, raw=True)
from base64 import b64decode
display({"image/png": b64decode("${png}")}, {"image/jpeg": "${jpeg}"}, raw=True)
print("after")
42` });
  await call('evaluate_cell', { Cell });
  let outputs;
  await expect.poll(async () => {
    const cells = await call('list_cells', { Notebook: notebook.id });
    outputs = cells.filter(cell => cell.Type === 'Output');
    return outputs.map(cell => cell.Display);
  }, { timeout: 20_000 }).toEqual([
    'html', 'latex', 'html', 'html', 'markdown', 'image', 'image', 'html',
  ]);
  const contents = await Promise.all(outputs.map(cell => call('read_content', { Cell: cell.Id })));
  expect(contents).toEqual([
    expect.stringContaining('before &lt;plot&gt;'), 'x^2', '<svg></svg>', '<b>Hello</b>',
    '**bold**', `data:image/png;base64,${png}`, `data:image/jpeg;base64,${jpeg}`,
    expect.stringMatching(/after.*42/s),
  ]);

  for (const url of contents.slice(5, 7)) {
    const image = notebook.page.locator(`img[src="${url}"]`);
    await expect.poll(() => image.evaluate(img => img.naturalWidth)).toBe(1);
  }
  const sources = await notebook.page.evaluate(inputs => inputs.map(data => {
    const element = document.createElement('div');
    new window.SupportedCells.image.view({ element }, data);
    return element.querySelector('img').getAttribute('src');
  }), [`base64:${png}`, `base64:${jpeg}`, 'test.png']);
  expect(sources).toEqual([contents[5], contents[6], expect.stringMatching(/^test\.png\?noCache=\d+$/)]);
});
