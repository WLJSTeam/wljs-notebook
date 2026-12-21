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
  const job = await call('kernel_evaluate', { Expression: 'Pause[60]; 1', TimeLimit: 65, Detached: true });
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
