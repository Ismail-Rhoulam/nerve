/**
 * common.ts — shared helpers for the atomic action modules.
 *
 * Each action receives an `ActionContext` (the live page, the validated params,
 * and the dry_run flag) and returns an `ActionOutcome` (a result object + the
 * Plane-B events to emit). Actions perform ONE atomic thing: navigate, optionally
 * dwell/type, then a single mutating click — which `dry_run` skips.
 */

import type { PageLike } from "../session.js";
import type { Params, WorkerEvent } from "../types.js";

export interface ActionContext {
  page: PageLike;
  userId: string;
  params: Params;
  dryRun: boolean;
}

export interface ActionOutcome {
  result: Record<string, unknown>;
  events: WorkerEvent[];
}

/** jitter(base) => base..2*base, so pacing is never a fixed pattern (.docs/05 #8). */
export function jitter(base: number): number {
  if (base <= 0) return 0;
  return base + Math.floor(Math.random() * base);
}

/** Pull a required string param or throw a precise error (caught as a `failed` event). */
export function requireParam(params: Params, key: keyof Params): string {
  const value = params[key];
  if (typeof value !== "string" || value.length === 0) {
    throw new Error(`action requires params.${String(key)} but it was missing or empty`);
  }
  return value;
}

/**
 * Navigate to the action target and let the SPA settle. Applies the Elixir-decided
 * base delay (with jitter) first — the worker honors pacing, it does not compute it.
 */
export async function navigateToTarget(
  page: PageLike,
  targetUrl: string,
  params: Params,
  settleMs: number,
): Promise<void> {
  const baseDelay = typeof params.delay_ms === "number" ? params.delay_ms : 0;
  if (baseDelay > 0) {
    await page.waitForTimeout(jitter(baseDelay));
  }
  await page.goto(targetUrl, { waitUntil: "domcontentloaded" });
  await page.waitForTimeout(jitter(settleMs));
}
