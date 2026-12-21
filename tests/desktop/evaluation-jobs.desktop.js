import { existsSync } from 'node:fs';
import path from 'node:path';
import { test, expect } from './fixtures';
import { Client } from '@modelcontextprotocol/sdk/client/index.js';
import { StreamableHTTPClientTransport } from '@modelcontextprotocol/sdk/client/streamableHttp.js';

test.use({ desktopEnv: { WL_READ_ONLY: '0' } });

test('detached jobs use short IDs and deliver results to the submitting session', async ({ desktop, notebook }) => {
  const call = async (name, args) => {
    const response = await desktop.callTool(name, args);
    expect(response.isError, response.content[0]?.text).toBeFalsy();
    return response.structuredContent.result;
  };

  const cell = notebook.cells.find(cell => cell.Type === 'Input');
  // Wait for the notebook's evaluator to be ready before submitting work.
  await expect.poll(async () => (await call('list_kernels')).length, { timeout: 60_000 }).toBeGreaterThan(0);
  const kernelJob = await call('kernel_evaluate', { Expression: 'Pause[1]; 42', Detached: true });
  const cellJob = await call('evaluate_cell', { Cell: cell.Id, Detached: true });
  for (const job of [kernelJob, cellJob]) {
    expect(job.JobId).toMatch(/^\d{3,}$/);
    expect(job.Status).toBe('pending');
  }
  expect(cellJob.JobId).not.toBe(kernelJob.JobId);

  const other = new Client({ name: 'other', version: '1' });
  const endpoint = await desktop.app.evaluate(() => globalThis.__WLJS_NOTEBOOK_MCP_SERVER__.url);
  const transport = new StreamableHTTPClientTransport(new URL(endpoint));
  await other.connect(transport);
  try {
    expect((await other.callTool({ name: 'get_pending', arguments: {} })).structuredContent.result).toEqual([]);
    expect((await other.callTool({ name: 'get_pending', arguments: { JobId: cellJob.JobId } })).isError).toBe(true);
  } finally {
    await transport.terminateSession();
    await other.close();
  }

  await expect.poll(() => call('get_pending', { JobId: kernelJob.JobId })).toMatchObject({
    Status: 'completed', Result: '42',
  });
  await expect.poll(() => call('get_pending', {})).toEqual([
    expect.objectContaining({ JobId: cellJob.JobId, Status: 'completed', Result: expect.any(Array) }),
  ]);
  expect(await call('get_pending', {})).toEqual([]);
  expect((await call('get_pending', { JobId: kernelJob.JobId })).Result).toBe('42');
});

for (const name of ['kernel_evaluate', 'evaluate_cell']) {
  test(`${name} runs detached past 20 seconds and honors an explicit TimeLimit`, async ({ desktop, notebook }) => {
    test.setTimeout(100_000);
    const call = async (tool, args) => {
      const response = await desktop.callTool(tool, args);
      expect(response.isError, response.content[0]?.text).toBeFalsy();
      return response.structuredContent.result;
    };
    await expect.poll(async () => (await call('list_kernels')).length, { timeout: 60_000 }).toBeGreaterThan(0);
    const Expression = 'Pause[30]; 42';
    const Cell = notebook.cells.find(cell => cell.Type === 'Input').Id;
    const args = name === 'evaluate_cell' ? { Cell } : { Expression };
    if (name === 'evaluate_cell') {
      await call('set_cell_lines', { Cell, From: 1, To: 1, Content: Expression });
    }

    const collect = async options => {
      const job = await call(name, { ...args, Detached: true, ...options });
      expect(job.Status).toBe('pending');
      let status;
      await expect.poll(async () => {
        status = await call('get_pending', { JobId: job.JobId });
        return status.Status;
      }, { timeout: 40_000 }).toBe('completed');
      return status.Result;
    };
    const result = await collect({});
    if (name === 'evaluate_cell') {
      expect(result).toContainEqual(expect.objectContaining({ Type: 'Output', Content: '42' }));
    } else {
      expect(result).toBe('42');
    }
    expect(await collect({ TimeLimit: 1 })).toBe('$TimedOut');
  });
}

test('kernel_abort interrupts a shared kernel and removes its pending jobs across sessions', async ({ desktop, notebook }) => {
  const call = async (name, args) => {
    const response = await desktop.callTool(name, args);
    expect(response.isError, response.content[0]?.text).toBeFalsy();
    return response.structuredContent.result;
  };
  await expect.poll(async () => (await call('list_kernels')).length, { timeout: 60_000 }).toBeGreaterThan(0);
  const [{ Id: Kernel }] = await call('list_kernels');
  const done = await call('kernel_evaluate', { Expression: '21 * 2', Kernel, Detached: true });
  // This synchronous call also ensures that the preceding evaluation has finished.
  expect(await call('kernel_evaluate', { Expression: '1', Kernel })).toBe('1');
  const job = await call('kernel_evaluate', { Expression: 'Pause[60]; 1', Detached: true });
  const endpoint = await desktop.app.evaluate(() => globalThis.__WLJS_NOTEBOOK_MCP_SERVER__.url);
  const other = new Client({ name: 'abort-test', version: '1' });
  const transport = new StreamableHTTPClientTransport(new URL(endpoint));
  await other.connect(transport);
  try {
    const otherCall = (name, args = {}) => other.callTool({ name, arguments: args });
    expect((await otherCall('kernel_abort', { Kernel: 'missing' })).isError).toBe(true);
    expect(await call('get_pending', { JobId: job.JobId })).toMatchObject({ Status: 'pending' });
    const Cell = notebook.cells.find(cell => cell.Type === 'Input').Id;
    const queued = await otherCall('evaluate_cell', { Cell, Detached: true });
    expect(queued.structuredContent?.result.Status).toBe('pending');
    const aborted = await otherCall('kernel_abort', { Kernel });
    expect(aborted.structuredContent?.result, aborted.content[0]?.text).toEqual({ Kernel, Removed: 2 });
    expect((await otherCall('get_pending')).structuredContent.result).toEqual([]);
    expect(await call('get_pending')).toEqual([{ JobId: done.JobId, Status: 'completed', Result: '42' }]);
    expect((await desktop.callTool('get_pending', { JobId: job.JobId })).isError).toBe(true);
    expect(await call('kernel_evaluate', { Expression: '6 * 7' })).toBe('42');

    await call('kernel_evaluate', { Expression: 'Pause[60]', Detached: true, TimeLimit: 65 });
    expect(await call('kernel_abort')).toEqual({ Kernel, Removed: 1 });
    expect(await call('get_pending')).toEqual([]);
  } finally {
    await transport.terminateSession();
    await other.close();
  }
});

test('job-scoped abort removes queued work and interrupts the submitted head', async ({ desktop, desktopDir, notebook }) => {
  test.setTimeout(90_000);
  const call = async (name, args = {}) => {
    const response = await desktop.callTool(name, args);
    expect(response.isError, response.content[0]?.text).toBeFalsy();
    return response.structuredContent.result;
  };
  await expect.poll(async () => (await call('list_kernels')).length, { timeout: 60_000 }).toBeGreaterThan(0);
  const [{ Id: Kernel }] = await call('list_kernels');
  const status = async () => (await call('list_kernels')).find(k => k.Id === Kernel);
  const Cell = notebook.cells.find(cell => cell.Type === 'Input').Id;
  const marker = path.join(desktopDir, 'cell-started');
  await call('set_cell_lines', { Cell, From: 1, To: 1, Content: `CreateFile[${JSON.stringify(marker)}]; Pause[45]; runningCellFinished = True` });
  const running = await call('evaluate_cell', { Cell, Detached: true });
  await expect.poll(status).toMatchObject({ APIBusy: true, Origin: { Type: 'MCP', Cell, JobId: running.JobId, Session: expect.any(String), ThisSession: true, State: 'submitted' } });

  await expect.poll(() => existsSync(marker)).toBe(true);
  const other = new Client({ name: 'neighbor', version: '1' });
  const endpoint = await desktop.app.evaluate(() => globalThis.__WLJS_NOTEBOOK_MCP_SERVER__.url);
  const transport = new StreamableHTTPClientTransport(new URL(endpoint));
  await other.connect(transport);
  try {
    const otherCall = (name, args = {}) => other.callTool({ name, arguments: args });
    expect((await otherCall('list_kernels')).structuredContent.result).toContainEqual(
      expect.objectContaining({ Origin: expect.objectContaining({ JobId: running.JobId, ThisSession: false }) }));
    expect((await otherCall('kernel_abort', { JobId: running.JobId })).isError).toBe(true);
    const survivor = (await otherCall('kernel_evaluate', { Expression: 'Pause[1]; 42', Detached: true })).structuredContent.result;
    const queued = await call('kernel_evaluate', { Expression: 'queuedJobRan = True', Detached: true });
    expect(await call('kernel_abort', { JobId: queued.JobId })).toMatchObject({ Kernel, Removed: 1 });
    expect(await status()).toMatchObject({ APIBusy: true, Origin: { JobId: running.JobId } });
    expect((await desktop.callTool('kernel_abort', { JobId: running.JobId, Kernel })).isError).toBe(true);
    expect(await call('kernel_abort', { JobId: running.JobId })).toMatchObject({ Kernel, Removed: 1 });
    expect((await desktop.callTool('kernel_abort', { JobId: running.JobId })).isError).toBe(true);
    await expect.poll(async () => (await otherCall('get_pending', { JobId: survivor.JobId })).structuredContent.result)
      .toMatchObject({ Status: 'completed', Result: '42' });
    expect(await call('get_pending')).toEqual([]);
    expect(await call('kernel_evaluate', { Expression: 'Or @@ (TrueQ /@ {runningCellFinished, queuedJobRan})' })).toBe('False');
    await expect.poll(status).toMatchObject({ APIBusy: false, Origin: null });
    const finished = await call('kernel_evaluate', { Expression: '17', Detached: true });
    const tailMarker = path.join(desktopDir, 'kernel-started');
    const tail = await call('kernel_evaluate', { Expression: `CreateFile[${JSON.stringify(tailMarker)}]; Pause[45]; kernelTailRan = True`, Detached: true });
    await expect.poll(() => existsSync(tailMarker)).toBe(true);
    await expect.poll(status).toMatchObject({ Origin: { JobId: tail.JobId, State: 'submitted' } });
    // The old job is still unread. Cancelling it must not hit the new occupant.
    expect((await desktop.callTool('kernel_abort', { JobId: finished.JobId })).isError).toBe(true);
    expect((await otherCall('kernel_abort', { JobId: survivor.JobId })).isError).toBe(true);
    expect((await desktop.callTool('kernel_abort', { jobId: finished.JobId })).isError).toBe(true);
    expect(await call('kernel_abort', { JobId: tail.JobId })).toMatchObject({ Removed: 1 });
    expect(await call('kernel_evaluate', { Expression: 'TrueQ[kernelTailRan]' })).toBe('False');
    expect(await call('get_pending', { JobId: finished.JobId })).toMatchObject({ Result: '17' });
  } finally {
    await transport.terminateSession();
    await other.close();
  }
});

test('a queued detached cell can be cancelled during an interactive notebook evaluation', async ({ desktop, desktopDir, notebook }) => {
  test.setTimeout(90_000);
  const call = async (name, args = {}) => {
    const response = await desktop.callTool(name, args);
    expect(response.isError, response.content[0]?.text).toBeFalsy();
    return response.structuredContent.result;
  };
  const cell = notebook.cells.find(cell => cell.Type === 'Input');
  const queued = await call('add_cell', { Notebook: notebook.id, After: cell.Id, Content: 'queuedCellRan = True' });
  const marker = path.join(desktopDir, 'interactive-started');
  await call('set_cell_lines', { Cell: cell.Id, From: 1, To: 1, Content: `CreateFile[${JSON.stringify(marker)}]; Pause[5]; interactiveFinished = True` });
  await notebook.page.locator('.cm-content').first().press('Shift+Enter');
  await expect.poll(() => existsSync(marker), { timeout: 60_000 }).toBe(true);
  const status = async () => (await call('list_kernels'))[0];
  expect(await status()).toMatchObject({ APIBusy: false, Origin: null });
  const head = await call('kernel_evaluate', { Expression: '42', Detached: true });
  const job = await call('evaluate_cell', { Cell: queued, Detached: true });
  expect(await call('kernel_abort', { JobId: job.JobId })).toMatchObject({ Removed: 1 });
  expect(await status()).toMatchObject({ APIBusy: true, Origin: { JobId: head.JobId } });
  await expect.poll(() => call('get_pending', { JobId: head.JobId }), { timeout: 12_000 }).toMatchObject({ Result: '42' });
  expect(await call('kernel_evaluate', { Expression: 'TrueQ[interactiveFinished] && !TrueQ[queuedCellRan]' })).toBe('True');
});

test('a kernel exit fails both the submitted job and work queued for that kernel', async ({ desktop, notebook }) => {
  test.setTimeout(75_000);
  const call = async (name, args = {}) => {
    const response = await desktop.callTool(name, args);
    expect(response.isError, response.content[0]?.text).toBeFalsy();
    return response.structuredContent.result;
  };
  await expect.poll(async () => (await call('list_kernels')).length, { timeout: 60_000 }).toBeGreaterThan(0);
  const head = await call('kernel_evaluate', { Expression: 'Pause[2]; Quit[]', Detached: true });
  const queued = await call('evaluate_cell', { Cell: notebook.cells.find(cell => cell.Type === 'Input').Id, Detached: true });
  for (const { JobId } of [head, queued]) {
    await expect.poll(() => call('get_pending', { JobId }), { timeout: 35_000 })
      .toMatchObject({ Status: 'failed', Error: expect.stringContaining('stopped or restarted') });
  }
});
