/**
 * runDiscover.ts — the read-only sibling of runAction.ts for the SOURCING seam.
 *
 *   restore (SOURCING storageState + SOURCING rotating proxy + geo-consistent
 *            emulation)
 *     -> health-check
 *        -> healthy:   harvest PUBLIC candidates -> save refreshed session
 *        -> unhealthy: re-auth path (NO scrape, mutate NOTHING)
 *     -> close context+browser   (ALWAYS, in finally — a leaked Chromium is RAM loss)
 *
 * The sourcing identity has its OWN storageState file (separate subdir) and its
 * OWN rotating-residential proxy — NEVER a per-user warming session/proxy
 * (.docs/06). Returns the /discover contract shape: {ok, session_health,
 * candidates, next_cursor} on the happy path, or the reauth shape on a dead
 * session. ALL filtering/scoring/dedup is upstream in Elixir; this harvests and
 * reports PUBLIC fields only.
 */

import { dispatchDiscover } from "./actions/discover/index.js";
import { resolveProxy } from "./proxy.js";
import {
  checkSessionHealth,
  saveSession,
  sourcingSessionPathFor,
  type BrowserLauncher,
  type BrowserLike,
  type BrowserContextLike,
} from "./session.js";
import { ACTION_TIMEOUT_MS, LAUNCH_ARGS } from "./runAction.js";
import type { DiscoverRequest, DiscoverResponse } from "./types.js";

/** Geo emulation defaults — identical neutral fallback to runAction (US/UTC).
 * Elixir SHOULD derive these from the sourcing proxy's geography. */
const DEFAULT_LOCALE = "en-US";
const DEFAULT_TIMEZONE = "UTC";

export interface RunDiscoverDeps {
  launcher: BrowserLauncher;
  /** Override the sourcing storageState path resolver (tests inject a temp dir). */
  sessionPath?: (sessionId: string) => string;
}

export async function runDiscover(
  req: DiscoverRequest,
  deps: RunDiscoverDeps,
): Promise<DiscoverResponse> {
  const proxy = resolveProxy(req.proxy_url);
  const storageStatePath = (deps.sessionPath ?? sourcingSessionPathFor)(req.session_id);
  const locale = DEFAULT_LOCALE;
  const timezoneId = DEFAULT_TIMEZONE;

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

    // Health-check BEFORE harvesting. On a dead session, scrape NOTHING.
    const health = await checkSessionHealth(page);
    if (health !== "ok") {
      return { ok: false, session_health: health, reauth_required: true };
    }

    const outcome = await dispatchDiscover(page, req);

    // Persist the REFRESHED sourcing session so rotated cookies carry forward.
    await saveSession(context, storageStatePath);

    return {
      ok: true,
      session_health: "ok",
      candidates: outcome.candidates,
      next_cursor: outcome.next_cursor,
    };
  } finally {
    // ALWAYS close — success, throw, and reauth alike.
    await context?.close().catch(() => {});
    await browser?.close().catch(() => {});
  }
}
