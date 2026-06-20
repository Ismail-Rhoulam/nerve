/**
 * pool.test.ts — the slot pool is the RAM cap and the roster (N). Assert it never
 * runs more than N actions concurrently, reports queue depth + utilization, and
 * releases a slot even when the action throws (a leaked slot = leaked Chromium RAM).
 */

import { describe, it, expect } from "vitest";
import { SlotPool } from "../src/pool.js";

/** A controllable deferred so a test can hold a slot open. */
function deferred<T = void>(): { promise: Promise<T>; resolve: (v: T) => void } {
  let resolve!: (v: T) => void;
  const promise = new Promise<T>((r) => {
    resolve = r;
  });
  return { promise, resolve };
}

describe("SlotPool", () => {
  it("rejects a non-positive slot count", () => {
    expect(() => new SlotPool(0)).toThrow();
    expect(() => new SlotPool(-1)).toThrow();
    expect(() => new SlotPool(1.5)).toThrow();
  });

  it("never exceeds N concurrent actions and tracks peak", async () => {
    const N = 3;
    const pool = new SlotPool(N);
    const total = 10;

    let active = 0;
    let peak = 0;
    const gates = Array.from({ length: total }, () => deferred());

    const runs = gates.map((g, i) =>
      pool.run(async () => {
        active += 1;
        peak = Math.max(peak, active);
        // Hold the slot until the test releases this task.
        await g.promise;
        active -= 1;
        return i;
      }),
    );

    // Let the scheduler place the first wave.
    await Promise.resolve();
    await new Promise((r) => setTimeout(r, 0));

    // At most N can be active; the rest queue.
    expect(active).toBe(N);
    const mid = pool.metrics();
    expect(mid.slotsBusy).toBe(N);
    expect(mid.slotsTotal).toBe(N);
    expect(mid.slotUtilization).toBe(1);
    expect(mid.queueDepth).toBe(total - N);

    // Release everything in order; drain.
    for (const g of gates) g.resolve();
    const results = await Promise.all(runs);

    expect(results.sort((a, b) => a - b)).toEqual([0, 1, 2, 3, 4, 5, 6, 7, 8, 9]);
    expect(peak).toBeLessThanOrEqual(N);
    expect(peak).toBe(N);

    // Fully drained: idle.
    const end = pool.metrics();
    expect(end.slotsBusy).toBe(0);
    expect(end.queueDepth).toBe(0);
    expect(end.slotUtilization).toBe(0);
  });

  it("releases the slot when the action throws", async () => {
    const pool = new SlotPool(1);

    await expect(
      pool.run(async () => {
        throw new Error("boom");
      }),
    ).rejects.toThrow("boom");

    // Slot must be free again, or the next action would deadlock.
    const ok = await pool.run(async () => "recovered");
    expect(ok).toBe("recovered");
    expect(pool.metrics().slotsBusy).toBe(0);
  });

  it("hands a freed slot to the longest waiter (FIFO)", async () => {
    const pool = new SlotPool(1);
    const order: number[] = [];
    const hold = deferred();

    const first = pool.run(async () => {
      await hold.promise;
      order.push(1);
    });
    const second = pool.run(async () => {
      order.push(2);
    });
    const third = pool.run(async () => {
      order.push(3);
    });

    await new Promise((r) => setTimeout(r, 0));
    expect(pool.metrics().queueDepth).toBe(2);

    hold.resolve();
    await Promise.all([first, second, third]);
    expect(order).toEqual([1, 2, 3]);
  });
});
