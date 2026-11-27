import assert from "node:assert/strict";
import test from "node:test";
import { startBackgroundJobs } from "../src/config/background-jobs.js";

const settle = () => new Promise((resolve) => setImmediate(resolve));
const fixture = (options = {}) => {
  const schedules = [], removed = [], logs = [];
  let deliveries = 0, cleanups = 0;
  const jobs = startBackgroundJobs({
    env: {},
    deliverNotifications: async () => { deliveries++; },
    cleanupMedia: async () => { cleanups++; },
    schedule: (callback, delay) => {
      const timer = { callback, delay, unref() { this.unreferenced = true; } };
      schedules.push(timer);
      return timer;
    },
    unschedule: (timer) => removed.push(timer),
    logger: { warn: (message) => logs.push(JSON.parse(message)) },
    ...options,
  });
  return { jobs, schedules, removed, logs,
    counts: () => ({ deliveries, cleanups }) };
};

test("disabled background jobs schedule nothing and perform no startup database work", async () => {
  const f = fixture({ env: { BACKGROUND_JOBS_ENABLED: "false" } });
  await settle();
  assert.deepEqual(f.schedules, []);
  assert.deepEqual(f.counts(), { deliveries: 0, cleanups: 0 });
  f.jobs.stop();
  assert.deepEqual(f.removed, []);
});

test("existing deployments keep delivery and cleanup intervals, and stop cancels both", async () => {
  for (const env of [{}, { BACKGROUND_JOBS_ENABLED: "true" }]) {
    const f = fixture({ env });
    await settle();
    assert.deepEqual(f.schedules.map((timer) => timer.delay), [15000, 60000]);
    assert.ok(f.schedules.every((timer) => timer.unreferenced));
    assert.deepEqual(f.counts(), { deliveries: 1, cleanups: 0 });
    await f.schedules[0].callback();
    await f.schedules[1].callback();
    assert.deepEqual(f.counts(), { deliveries: 2, cleanups: 1 });
    f.jobs.stop();
    f.jobs.stop();
    assert.equal(f.removed.length, 2);
    for (const timer of f.schedules) await timer.callback();
    assert.deepEqual(f.counts(), { deliveries: 2, cleanups: 1 });
  }
});

test("background work does not overlap and failures log only stable codes", async () => {
  let release, calls = 0;
  const pending = new Promise((resolve) => { release = resolve; });
  const f = fixture({
    deliverNotifications: async () => { calls++; await pending; },
    cleanupMedia: async () => { throw new Error("private-driver-sentinel"); },
  });
  await f.schedules[0].callback();
  assert.equal(calls, 1);
  release();
  await settle();
  await f.schedules[0].callback();
  assert.equal(calls, 2);
  await f.schedules[1].callback();
  assert.deepEqual(f.logs, [{ code: "MEDIA_CLEANUP_PENDING" }]);
  f.jobs.stop();

  const failed = fixture({ deliverNotifications: async () => { throw new Error("private-driver-sentinel"); } });
  await settle();
  assert.deepEqual(failed.logs, [{ code: "NOTIFICATION_DELIVERY_PENDING" }]);
  failed.jobs.stop();
});
