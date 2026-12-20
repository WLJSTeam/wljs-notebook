import { test as base, expect } from '@playwright/test';
import { _electron as electron } from 'playwright';
import { Client } from '@modelcontextprotocol/sdk/client/index.js';
import { StreamableHTTPClientTransport } from '@modelcontextprotocol/sdk/client/streamableHttp.js';
import { copyFile, mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { createServer } from 'node:net';

// The proxy always calls the WLJS API on port 20560. Fail before starting a
// second desktop process if it would end up talking to another developer session.
async function requireFreePort(port) {
  const probe = createServer();
  await new Promise((resolve, reject) => {
    probe.once('error', error => reject(new Error(`Desktop test needs port ${port}: ${error.message}`)));
    probe.listen(port, '127.0.0.1', () => probe.close(resolve));
  });
}

export const test = base.extend({
  notebookFile: [path.resolve(__dirname, '../integration/notebook.wln'), { option: true }],
  desktopEnv: [{}, { option: true, scope: 'worker' }],

  desktopDir: [async ({}, use) => {
    const dir = await mkdtemp(path.join(tmpdir(), 'wljs-desktop-test-'));
    try {
      await use(dir);
    } finally {
      await rm(dir, { recursive: true, force: true, maxRetries: 3 });
    }
  }, { scope: 'worker' }],

  desktop: [async ({ desktopDir, desktopEnv }, use) => {
    await requireFreePort(20560);
    await requireFreePort(20564);
    const client = new Client({ name: 'wljs-desktop-tests', version: '1.0.0' });
    const app = await electron.launch({
      args: [path.resolve(__dirname, '../..'), '--user-data-dir=' + path.join(desktopDir, 'profile')],
      env: {
        ...process.env,
        WL_READ_ONLY: '1',
        ...desktopEnv,
        WL_MCP_HOST: '127.0.0.1', WL_MCP_PORT: '20564', WL_MCP_PATH: '/',
      },
    });
    try {
      const endpoint = () => app.evaluate(() => globalThis.__WLJS_NOTEBOOK_MCP_SERVER__?.url);
      await expect.poll(endpoint, { timeout: 90_000, message: 'Waiting for the desktop MCP server' }).toBeTruthy();
      await client.connect(new StreamableHTTPClientTransport(new URL(await endpoint())));
      // Return the raw MCP result so tests can inspect images, structured data and errors.
      const callTool = (name, args = {}) => client.callTool({ name, arguments: args });
      await use({ app, client, callTool });
    } finally {
      try {
        await client.close();
      } finally {
        await app.close();
      }
    }
  }, { scope: 'worker', timeout: 120_000 }],

  notebook: async ({ desktop, desktopDir, notebookFile }, use) => {
    const { app, callTool } = desktop;
    const notebookDir = await mkdtemp(path.join(desktopDir, 'notebook-'));
    const file = path.join(notebookDir, path.basename(notebookFile));
    await copyFile(notebookFile, file);
    await app.evaluate(({ app }, filename) => {
      app.emit('open-file', { preventDefault() {} }, filename);
    }, file);

    const windowForFile = () => app.windows().find(page => decodeURIComponent(page.url()).endsWith(file));
    await expect.poll(() => Boolean(windowForFile()), { timeout: 15_000, message: 'Waiting for ' + file }).toBe(true);
    const page = windowForFile();
    try {
      await page.locator('.cframe').first().waitFor();
      const listed = await callTool('list_notebooks');
      expect(listed.isError, listed.content[0]?.text).toBeFalsy();
      const entry = listed.structuredContent.result.find(nb => nb.Path === file && nb.Opened);
      expect(entry, 'Open test notebook in list_notebooks').toBeDefined();
      const cells = await callTool('list_cells', { Notebook: entry.Id });
      expect(cells.isError, cells.content[0]?.text).toBeFalsy();
      await use({ page, id: entry.Id, cells: cells.structuredContent.result });
    } finally {
      await page.close();
    }
  },
});

export { expect };
