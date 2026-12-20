# Desktop MCP integration tests

Run the suite from the repository root.

```sh
npm run test:desktop-mcp
```

Use a machine where the development app can launch Electron and a licensed Wolfram kernel. Install the root npm dependencies and leave local ports 20560 (WLJS) and 20564 (MCP) free. The suite starts the app from this checkout, uses a temporary Electron profile, and opens a fresh copy of the test notebook for each case. Electron loads the bundled proxy and renderer, so rebuild the corresponding bundle after editing its JavaScript source.

## Add a test

Create a `*.desktop.js` file in this directory and import `test` and `expect` from `./fixtures`. This example checks that the default notebook lists its input cell.

```js
import { test, expect } from './fixtures';

test('list_cells includes the input cell', async ({ desktop, notebook }) => {
  const result = await desktop.callTool('list_cells', { Notebook: notebook.id });
  expect(result.isError, result.content[0]?.text).toBeFalsy();
  expect(result.structuredContent.result).toContainEqual(
    expect.objectContaining({ Type: 'Input', Display: 'codemirror' }),
  );
});
```

`desktop.callTool` returns the complete MCP response. Use `content` to check what the model receives, `structuredContent` for structured results, and `isError` for tool failures. The `notebook` fixture also exposes the notebook ID and its Playwright page. Use `test.use({ notebookFile: ... })` with an absolute path for a different self-contained notebook. Tests that need editing or evaluation can enable those tools with `test.use({ desktopEnv: { WL_READ_ONLY: '0' } })`.

[render-cell.desktop.js](./render-cell.desktop.js) shows a real Electron capture, a deterministic byte-for-byte PNG check, and failure cases. Run a single case with `npm run test:desktop-mcp -- -g "malformed PNGs"`.
