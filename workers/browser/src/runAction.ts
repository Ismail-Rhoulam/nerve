/**
 * runAction.ts — the load-bearing cycle for ONE atomic action:
 *
 *   restore (storageState + pinned proxy + geo-consistent emulation)
 *     -> health-check
 *        -> healthy:   act  -> save refreshed session
 *        -> unhealthy: re-auth path (mutate NOTHING, no action taken)
 *     -> close context+browser   (ALWAYS, in finally — a leaked Chromium is a RAM leak)
 *
 * Returns the HTTP contract shape: {ok, session_health, result, events} on the
 * happy path, or {ok:false, session_health, reauth_required:true} when the
 * session is expired/challenged. ALL caps/window/cadence judgment is upstream in
 * Elixir; this function performs exactly one action and reports.
 */

import { dispatchAction, type ActionContext } from "./actions/index.js";
import { resolveProxy } from "./proxy.js";
import {
  checkSessionHealth,
  saveSession,
  sessionPathFor,
  type BrowserLauncher,
  type BrowserLike,
  type BrowserContextLike,
} from "./session.js";
import type { ExecuteRequest, ExecuteResponse } from "./types.js";

/** Launch tuning. Chrome-for-Testing is heavy — cap V8 + shared memory so one
 * context/one page stays within the RAM a slot budgets (gh#38489). */
const LAUNCH_ARGS = ["--disable-dev-shm-usage", "--js-flags=--max-old-space-size=512"];
const ACTION_TIMEOUT_MS = 45_000;

/** Default geo when Elixir does not pass one. Elixir SHOULD derive it from the
 * proxy assignment; this is only a safe fallback, never a geo-inconsistency source
 * (US locale + UTC is neutral). */
const DEFAULT_LOCALE = "en-US";
const DEFAULT_TIMEZONE = "UTC";

export interface RunActionDeps {
  launcher: BrowserLauncher;
  /** Override the per-user storageState path resolver (tests inject a temp dir). */
  sessionPath?: (userId: string) => string;
}

export async function runAction(
  req: ExecuteRequest,
  deps: RunActionDeps,
): Promise<ExecuteResponse> {
  const proxy = resolveProxy(req.proxy_url);
  const storageStatePath = (deps.sessionPath ?? sessionPathFor)(req.user_id);
  const locale = typeof req.params.locale === "string" ? req.params.locale : DEFAULT_LOCALE;
  const timezoneId =
    typeof req.params.timezone_id === "string" ? req.params.timezone_id : DEFAULT_TIMEZONE;

  let browser: BrowserLike | undefined;
  let context: BrowserContextLike | undefined;
  try {
    browser = await deps.launcher.launch({
      channel: "chrome",
      headless: true,
      args: LAUNCH_ARGS,
      storageStatePath,
      proxy,
      locale,
      timezoneId,
    });
    context = await browser.newContext({
      storageState: storageStatePath,
      proxy,
      locale,
      timezoneId,
      viewport: { width: 1280, height: 800 },
    });
    context.setDefaultTimeout(ACTION_TIMEOUT_MS);
    const page = await context.newPage();

    // Health-check BEFORE acting. On expired/challenged, mutate nothing.
    const health = await checkSessionHealth(page);
    if (health !== "ok") {
      return { ok: false, session_health: health, reauth_required: true };
    }

    const ctx: ActionContext = {
      page,
      userId: req.user_id,
      params: req.params,
      dryRun: req.dry_run,
    };
    const outcome = await dispatchAction(req.action, ctx);

    // Persist the REFRESHED session so rotated cookies carry to the next action.
    await saveSession(context, storageStatePath);

    return {
      ok: true,
      session_health: "ok",
      result: outcome.result,
      events: outcome.events,
    };
  } finally {
    // ALWAYS close — on success, throw, and reauth alike. A leaked Chromium is a
    // leaked slot's worth of RAM, the one resource the roster (N) is sized against.
    await context?.close().catch(() => {});
    await browser?.close().catch(() => {});
  }
}

// Re-export so server.ts and tests share the same launch budget constants.
export { ACTION_TIMEOUT_MS, LAUNCH_ARGS };
