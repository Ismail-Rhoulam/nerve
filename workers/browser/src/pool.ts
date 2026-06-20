/**
 * pool.ts — the fixed-size slot pool. This is the RAM ceiling and the roster (N)
 * from .docs/05-safety.md: one slot is busy only during the seconds/minutes of an
 * actual browser action, and the slot count caps concurrent Chromium processes.
 *
 * It exposes the two operational numbers .docs/05 mandates instrumenting from day
 * one: queue depth (actions waiting for a free slot) and slot utilization (busy/total).
 *
 * No external queue, no second datastore — a plain in-process FIFO semaphore.
 * Elixir is the durable queue (Oban); this is only the localhost concurrency gate.
 */

export interface PoolMetrics {
  /** Actions accepted but waiting for a free slot. */
  queueDepth: number;
  /** Fraction of slots currently running an action, 0..1. */
  slotUtilization: number;
  /** Total slots (N). */
  slotsTotal: number;
  /** Slots currently busy. */
  slotsBusy: number;
}

interface Waiter {
  resolve: () => void;
}

export class SlotPool {
  private readonly total: number;
  private busy = 0;
  private readonly waiters: Waiter[] = [];

  constructor(slots: number) {
    if (!Number.isInteger(slots) || slots < 1) {
      throw new Error(`SlotPool requires a positive integer slot count, got: ${slots}`);
    }
    this.total = slots;
  }

  /** Total slot count (N). */
  get slots(): number {
    return this.total;
  }

  /**
   * Run `fn` inside a slot, blocking (async) until one is free. Guarantees the
   * slot is released on success AND on throw, so a failing action never leaks a
   * slot (the slot maps 1:1 to a Chromium process — a leak would be a RAM leak).
   * FIFO: the longest-waiting action gets the next freed slot.
   */
  async run<T>(fn: () => Promise<T>): Promise<T> {
    await this.acquire();
    try {
      return await fn();
    } finally {
      this.release();
    }
  }

  private acquire(): Promise<void> {
    if (this.busy < this.total) {
      this.busy += 1;
      return Promise.resolve();
    }
    return new Promise<void>((resolve) => {
      this.waiters.push({ resolve });
    });
  }

  private release(): void {
    const next = this.waiters.shift();
    if (next) {
      // Hand the slot directly to the next waiter; busy stays constant.
      next.resolve();
      return;
    }
    this.busy -= 1;
  }

  metrics(): PoolMetrics {
    return {
      queueDepth: this.waiters.length,
      slotUtilization: this.total === 0 ? 0 : this.busy / this.total,
      slotsTotal: this.total,
      slotsBusy: this.busy,
    };
  }
}
