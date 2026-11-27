import assert from "node:assert/strict";
import { once } from "node:events";
import test from "node:test";
import { createApp } from "../src/app.js";

const fixture = async (t, checkDatabaseConnection) => {
  const app = createApp({
    logging: false,
    clerkOptions: { issuer: "https://fixture.clerk.accounts.dev" },
    checkDatabaseConnection,
  });
  const server = app.listen(0, "127.0.0.1");
  await once(server, "listening");
  t.after(() => new Promise((resolve) => {
    server.close(resolve);
    server.closeAllConnections();
  }));
  return `http://127.0.0.1:${server.address().port}/api/v1`;
};

test("repeated unauthenticated liveness probes never call an unavailable database", async (t) => {
  let databaseChecks = 0;
  const base = await fixture(t, async () => {
    databaseChecks++;
    throw new Error("private-database-sentinel");
  });
  for (let i = 0; i < 10; i++) {
    const response = await fetch(`${base}/health/live`);
    assert.equal(response.status, 200);
    assert.equal(response.headers.get("cache-control"), "no-store");
    assert.deepEqual(await response.json(), {
      success: true,
      data: { status: "alive", service: "soundshare-backend" },
    });
  }
  assert.equal(databaseChecks, 0);
  const response = await fetch(`${base}/auth/me`);
  assert.equal(response.status, 401);
  assert.equal((await response.json()).error.code, "UNAUTHORIZED");
});

test("manual database health still reports failure without leaking driver details", async (t) => {
  const logs = [];
  t.mock.method(console, "error", (message) => logs.push(message));
  let databaseChecks = 0;
  const base = await fixture(t, async () => {
    databaseChecks++;
    throw new Error("private-database-sentinel");
  });
  const response = await fetch(`${base}/health`);
  assert.equal(response.status, 503);
  assert.equal(response.headers.get("cache-control"), "no-store");
  const body = await response.json();
  assert.equal(body.data.database.status, "disconnected");
  assert.equal(databaseChecks, 1);
  assert.equal(JSON.parse(logs[0]).code, "HEALTH_DATABASE_UNAVAILABLE");
  assert.ok(!JSON.stringify([body, logs]).includes("private-database-sentinel"));
});

test("manual database health retains the successful readiness response", async (t) => {
  let databaseChecks = 0;
  const base = await fixture(t, async () => {
    databaseChecks++;
    return { database_name: "test_fixture", current_time: "2026-11-27T00:00:00Z" };
  });
  const response = await fetch(`${base}/health`);
  assert.equal(response.status, 200);
  const body = await response.json();
  assert.equal(body.data.status, "healthy");
  assert.equal(body.data.database.status, "connected");
  assert.equal(databaseChecks, 1);
});
