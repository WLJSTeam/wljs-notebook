import assert from "node:assert/strict";
import test from "node:test";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { InMemoryTransport } from "@modelcontextprotocol/sdk/inMemory.js";
import { createWlMcpServer } from "../dist/wljs-mcp.mjs";

for (const [name, args] of [
  ["kernel_evaluate", { Expression: "2" }],
  ["evaluate_cell", { Cell: "input" }],
]) {
  test(`${name} waits for the evaluation time limit in seconds`, async (t) => {
    const server = createWlMcpServer(null, { promiseTimeoutMs: 220_000, pollIntervalMs: 1, readOnly: false });
    const client = new Client({ name: "test", version: "1" });
    const [clientTransport, serverTransport] = InMemoryTransport.createLinkedPair();
    await server.connect(serverTransport);
    await client.connect(clientTransport);
    t.after(() => client.close());

    let now = 0;
    let elapsed;
    let pending;
    t.mock.method(Date, "now", () => now);
    t.mock.method(globalThis, "fetch", async (url) => {
      if (url.pathname !== "/api/promise/") {
        pending = true;
        return Response.json({ Promise: "evaluation", JobId: "007" });
      }
      if (pending) {
        now += elapsed;
        pending = false;
        return Response.json({ ReadyQ: false });
      }
      return Response.json({ ReadyQ: true, Result: 2 });
    });

    elapsed = 240_000;
    const result = await client.callTool({ name, arguments: { ...args, TimeLimit: 300 } });
    assert.equal(result.structuredContent?.result, 2, result.content[0]?.text);

    for (const [limits, deadline] of [
      [{ TimeLimit: 300 }, 520_000],
      [{ TimeLimit: 0.5 }, 220_500],
      [{}, 240_000],
    ]) {
      elapsed = deadline - 1;
      const inTime = await client.callTool({ name, arguments: { ...args, ...limits } });
      assert.equal(inTime.structuredContent?.result, 2);

      elapsed = deadline;
      const expired = await client.callTool({ name, arguments: { ...args, ...limits } });
      assert.equal(expired.structuredContent?.result.Status, "pending");
      assert.equal(expired.structuredContent.result.JobId, "007");
      const collected = await client.callTool({ name: "get_pending", arguments: {} });
      assert.deepEqual(collected.structuredContent.result, [{ JobId: "007", Status: "completed", Result: 2 }]);
    }
  });
}

test("concurrent job reads share a poll and retain failed results for retry", async (t) => {
  const server = createWlMcpServer(null, { readOnly: false });
  const client = new Client({ name: "test", version: "1" });
  const [clientTransport, serverTransport] = InMemoryTransport.createLinkedPair();
  await server.connect(serverTransport);
  await client.connect(clientTransport);
  t.after(() => client.close());

  let polls = 0;
  let finishPoll;
  const pollStarted = new Promise(resolve => {
    t.mock.method(globalThis, "fetch", async url => {
      if (url.pathname !== "/api/promise/") return Response.json({ Promise: "raw", JobId: "008" });
      polls++;
      if (polls === 1) return Response.json({ ReadyQ: false });
      if (polls === 2) throw new Error("temporary connection failure");
      resolve();
      return new Promise(finish => { finishPoll = finish; });
    });
  });
  const call = (name, args = {}) => client.callTool({ name, arguments: args });
  await call("kernel_evaluate", { Expression: "2", Detached: true });
  assert.equal(polls, 0);
  assert.deepEqual((await call("get_pending")).structuredContent.result, [{ JobId: "008", Status: "pending" }]);
  assert.equal((await call("get_pending")).isError, true);

  const first = call("get_pending");
  await pollStarted;
  const second = call("get_pending");
  await new Promise(resolve => setImmediate(resolve));
  finishPoll(Response.json("kernel failed", { status: 409 }));
  const responses = await Promise.all([first, second]);
  const failure = { JobId: "008", Status: "failed", Error: "kernel failed" };
  assert.deepEqual(responses.flatMap(item => item.structuredContent.result), [failure]);
  assert.deepEqual((await call("get_pending", { JobId: "008" })).structuredContent.result, failure);
  assert.equal(polls, 3);
});
