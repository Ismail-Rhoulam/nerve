/**
 * common.ts — shared helpers for the atomic action modules.
 *
 * Each action receives an `ActionContext` (the live page, the validated params,
 * and the dry_run flag) and returns an `ActionOutcome` (a result object + the
 * Plane-B events to emit). Actions perform ONE atomic thing: navigate, optionally
 * dwell/type, then a single mutating click — which `dry_run` skips.
 */

import type { PageLike } from "../session.js";
import type { Action, ExternalEvidence, Params, WorkerEvent } from "../types.js";

export interface ActionContext {
  page: PageLike;
  userId: string;
  action: Action;
  linkedinAccountId: string;
  actionAttemptId: string;
  params: Params;
  dryRun: boolean;
  executeBefore: string;
  authorizeMutation: () => Promise<void>;
}

export interface ActionOutcome {
  result: Record<string, unknown>;
  externalEvidence: ExternalEvidence;
  events: WorkerEvent[];
}

export class OutcomeUnknownError extends Error {
  constructor(
    message: string,
    readonly externalEvidence: ExternalEvidence,
    options?: ErrorOptions,
  ) {
    super(message, options);
    this.name = "OutcomeUnknownError";
  }
}

export function evidence(
  ctx: ActionContext,
  targetUrl: string | null,
  mutationControl: string | null,
  mutationAttempted: boolean,
): ExternalEvidence {
  return {
    action: ctx.action,
    linkedin_account_id: ctx.linkedinAccountId,
    action_attempt_id: ctx.actionAttemptId,
    target_url: targetUrl,
    browser_url: ctx.page.url() || null,
    mutation_control: mutationControl,
    mutation_attempted: mutationAttempted,
    dry_run: ctx.dryRun,
  };
}

/** A rejected final click is ambiguous: LinkedIn may have applied the mutation. */
export async function finalMutationClick(
  ctx: ActionContext,
  targetUrl: string,
  control: string,
  click: () => Promise<void>,
  verify: () => Promise<boolean>,
): Promise<void> {
  if (Date.now() >= Date.parse(ctx.executeBefore)) {
    throw new Error("execution_deadline_expired");
  }

  await ctx.authorizeMutation();

  if (Date.now() >= Date.parse(ctx.executeBefore)) {
    throw new Error("execution_deadline_expired");
  }

  try {
    await click();
  } catch (cause) {
    throw new OutcomeUnknownError(
      `final ${control} click did not return a confirmed result`,
      evidence(ctx, targetUrl, control, true),
      { cause },
    );
  }

  for (let attempt = 0; attempt < 5; attempt += 1) {
    try {
      if (await verify()) return;
    } catch {
      // A SPA rerender can briefly detach the locator. Re-query on the next pass.
    }

    if (Date.now() >= Date.parse(ctx.executeBefore)) break;
    await ctx.page.waitForTimeout(300);
  }

  throw new OutcomeUnknownError(
    `final ${control} click returned without durable UI confirmation`,
    evidence(ctx, targetUrl, control, true),
  );
}

export async function requireEnabled(control: { isEnabled?: () => Promise<boolean> }, name: string): Promise<void> {
  if (control.isEnabled && !(await control.isEnabled())) throw new Error(`${name} control is disabled`);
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
