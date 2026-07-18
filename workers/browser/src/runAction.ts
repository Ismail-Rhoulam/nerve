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
import { OutcomeUnknownError } from "./actions/common.js";
import {
  PreDispatchEgressError,
  proxyFingerprint,
  readEgressIdentity,
} from "./egress.js";
import { resolveProxy } from "./proxy.js";
import {
  checkSessionHealth,
  installSessionState,
  removeSessionState,
  saveSession,
  sessionPathFor,
  type BrowserLauncher,
  type BrowserLike,
  type BrowserContextLike,
} from "./session.js";
import type { ExecuteRequest, ExecuteResponse, ExternalEvidence, WorkerEvent } from "./types.js";
import { authorizeMutation } from "./authorization.js";

/** Launch tuning. Chrome-for-Testing is heavy — cap V8 + shared memory so one
 * context/one page stays within the RAM a slot budgets (gh#38489). */
const LAUNCH_ARGS = ["--disable-dev-shm-usage", "--js-flags=--max-old-space-size=512"];
const ACTION_TIMEOUT_MS = 45_000;

export interface RunActionDeps {
  launcher: BrowserLauncher;
  /** Override the per-account storageState path resolver (tests inject a temp dir). */
  sessionPath?: (linkedinAccountId: string) => string;
  authorizeMutation?: (req: ExecuteRequest) => Promise<void>;
}

export async function runAction(
  req: ExecuteRequest,
  deps: RunActionDeps,
): Promise<ExecuteResponse> {
  const proxy = resolveProxy(req.proxy_url);
  const storageStatePath = (deps.sessionPath ?? sessionPathFor)(req.linkedin_account_id);
  const locale = req.locale;
  const timezoneId = req.timezone_id;

  let browser: BrowserLike | undefined;
  let context: BrowserContextLike | undefined;
  let completedEvidence: ExternalEvidence | undefined;
  try {
    await installSessionState(storageStatePath, req.storage_state);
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
      return {
        ok: false,
        outcome: "failed_safe",
        session_health: health,
        reauth_required: true,
        external_evidence: baseEvidence(req, page.url(), false),
      };
    }

    // Verify the live route in this exact context immediately before dispatch.
    // Any mismatch is classified before the action module can navigate or click.
    const egress = await readEgressIdentity(page);
    const fingerprint = proxyFingerprint(req.proxy_url, egress.ip);
    if (egress.ip !== req.expected_egress_ip) {
      throw new PreDispatchEgressError("proxy_egress_mismatch", egress, fingerprint);
    }
    if (fingerprint !== req.expected_proxy_fingerprint) {
      throw new PreDispatchEgressError("proxy_fingerprint_mismatch", egress, fingerprint);
    }
    if (egress.timezone !== req.timezone_id) {
      throw new PreDispatchEgressError("proxy_timezone_mismatch", egress, fingerprint);
    }

    const ctx: ActionContext = {
      page,
      userId: req.user_id,
      action: req.action,
      linkedinAccountId: req.linkedin_account_id,
      actionAttemptId: req.action_attempt_id,
      params: req.params,
      dryRun: req.dry_run,
      executeBefore: req.execute_before,
      authorizeMutation: () => (deps.authorizeMutation ?? authorizeMutation)(req),
    };
    const outcome = await dispatchAction(req.action, ctx);
    const externalEvidence: ExternalEvidence = {
      ...outcome.externalEvidence,
      egress_ip: egress.ip,
      egress_timezone: egress.timezone,
      proxy_fingerprint: fingerprint,
      connection_version: req.connection_version,
    };
    completedEvidence = externalEvidence;

    // Persist the REFRESHED session so rotated cookies carry to the next action.
    const storageState = await saveSession(context, storageStatePath);

    return {
      ok: true,
      outcome: "succeeded",
      session_health: "ok",
      result: outcome.result,
      external_evidence: externalEvidence,
      events: outcome.events,
      storage_state: storageState,
    };
  } catch (err) {
    const error = err instanceof PreDispatchEgressError
      ? err.code
      : err instanceof Error ? err.message : String(err);
    const unknownEvidence =
      err instanceof OutcomeUnknownError ? err.externalEvidence : completedEvidence;
    const outcome = unknownEvidence ? "outcome_unknown" : "failed_safe";
    const externalEvidence = unknownEvidence ?? {
      ...baseEvidence(req, null, false),
      ...(err instanceof PreDispatchEgressError
        ? {
            egress_ip: err.identity.ip,
            egress_timezone: err.identity.timezone,
            proxy_fingerprint: err.fingerprint,
          }
        : {}),
    };
    const events: WorkerEvent[] = [
      {
        event_type: outcome === "outcome_unknown" ? "action_outcome_unknown" : "action_failed_safe",
        payload: {
          action: req.action,
          action_attempt_id: req.action_attempt_id,
          outcome,
          dry_run: req.dry_run,
        },
      },
    ];
    return {
      ok: false,
      outcome,
      session_health: "ok",
      failed: true,
      error,
      external_evidence: externalEvidence,
      events,
    };
  } finally {
    // ALWAYS close — on success, throw, and reauth alike. A leaked Chromium is a
    // leaked slot's worth of RAM, the one resource the roster (N) is sized against.
    await context?.close().catch(() => {});
    await browser?.close().catch(() => {});
    await removeSessionState(storageStatePath).catch(() => {});
  }
}

function baseEvidence(
  req: ExecuteRequest,
  browserUrl: string | null,
  mutationAttempted: boolean,
): ExternalEvidence {
  const target = req.params.post_url ?? req.params.profile_url;
  return {
    action: req.action,
    linkedin_account_id: req.linkedin_account_id,
    action_attempt_id: req.action_attempt_id,
    target_url: typeof target === "string" ? target : null,
    browser_url: browserUrl,
    mutation_control: null,
    mutation_attempted: mutationAttempted,
    dry_run: req.dry_run,
    connection_version: req.connection_version,
  };
}

// Re-export so server.ts and tests share the same launch budget constants.
export { ACTION_TIMEOUT_MS, LAUNCH_ARGS };
