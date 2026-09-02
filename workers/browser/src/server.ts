/**
 * server.ts — the resident Node HTTP service Elixir's `BrowserOps` POSTs jobs to.
 *
 * Binds 127.0.0.1:8002 ONLY (the two-seams law: localhost/internal — never 0.0.0.0).
 * Holds Node + the Playwright module warm but NO warm browser; each /execute does
 * the full launch -> hydrate -> health-check -> act -> save -> close cycle in a
 * slot, then frees the slot. Concurrency is bounded by the SlotPool (the RAM cap).
 *
 *   GET  /health   -> {status:"ok", slots:N}
 *   GET  /metrics  -> {queue_depth, slot_utilization, slots_total, slots_busy}
 *   POST /execute  -> one atomic action; 422 on schema-invalid body
 *
 * No external queue, no second datastore — the durable queue is Elixir's Oban.
 */

import Fastify from "fastify";
import { withAccountMutex } from "./accountMutex.js";
import { SlotPool } from "./pool.js";
import { runAction, type RunActionDeps } from "./runAction.js";
import { runDiscover, type RunDiscoverDeps } from "./runDiscover.js";
import { runInboxSync } from "./runInboxSync.js";
import { runSessionValidation } from "./runSessionValidation.js";
import { ensureSessionsDir, playwrightLauncher, type BrowserLauncher } from "./session.js";
import { redact } from "./proxy.js";
import {
  DiscoverRequestSchema,
  ExecuteRequestSchema,
  InboxSyncRequestSchema,
  SessionValidationRequestSchema,
  type DiscoverResponse,
  type ExecuteFailedResponse,
  type ExecuteResponse,
  type HealthResponse,
  type InboxSyncResponse,
  type MetricsResponse,
  type SessionValidationResponse,
} from "./types.js";

export interface ServerConfig {
  slots: number;
  host: string;
  port: number;
  launcher: BrowserLauncher;
  /** Test seam: override the per-user storageState path resolver. */
  sessionPath?: RunActionDeps["sessionPath"];
  /** Test seam: override the SOURCING storageState path resolver (discovery). */
  sourcingSessionPath?: RunDiscoverDeps["sessionPath"];
  authorizeMutation?: RunActionDeps["authorizeMutation"];
}

export function configFromEnv(overrides: Partial<ServerConfig> = {}): ServerConfig {
  const slots = clampSlots(Number(process.env.WORKER_SLOTS ?? 4));
  return {
    slots,
    host: process.env.WORKER_HOST ?? "127.0.0.1",
    port: Number(process.env.WORKER_PORT ?? 8002),
    launcher: playwrightLauncher,
    ...overrides,
  };
}

function clampSlots(n: number): number {
  if (!Number.isFinite(n) || !Number.isInteger(n) || n < 1) return 4;
  // Upper bound is a guardrail: each slot is a Chromium's worth of RAM.
  return Math.min(n, 64);
}

/** Loopback hosts the worker is permitted to bind. The two-seams law is
 * localhost/internal only — fail CLOSED rather than trust the deployer. */
const LOOPBACK_HOSTS = new Set(["127.0.0.1", "::1", "localhost"]);

export function assertLoopbackHost(host: string): void {
  if (!LOOPBACK_HOSTS.has(host)) {
    throw new Error(
      `refusing to bind '${host}': the browser worker is an internal seam and may only bind ` +
        `loopback (${[...LOOPBACK_HOSTS].join(", ")}). Binding a public interface violates the ` +
        `two-seams localhost-only law (.docs/02-architecture.md).`,
    );
  }
}

export function buildServer(config: ServerConfig) {
  const app = Fastify({
    bodyLimit: 1_000_000,
    logger: {
      level: process.env.LOG_LEVEL ?? "info",
      // Never let proxy credentials reach a log line.
      redact: { paths: ["req.body.proxy_url", "req.body.storage_state"], censor: "[redacted]" },
    },
  });
  const pool = new SlotPool(config.slots);

  app.get("/health", async (): Promise<HealthResponse> => {
    return { status: "ok", slots: pool.slots };
  });

  app.get("/metrics", async (): Promise<MetricsResponse> => {
    const m = pool.metrics();
    return {
      queue_depth: m.queueDepth,
      slot_utilization: m.slotUtilization,
      slots_total: m.slotsTotal,
      slots_busy: m.slotsBusy,
    };
  });

  app.post(
    "/execute",
    async (
      request,
      reply,
    ): Promise<ExecuteResponse | ExecuteFailedResponse | { error: string; details: unknown }> => {
      const parsed = ExecuteRequestSchema.safeParse(request.body);
      if (!parsed.success) {
        reply.code(422);
        return { error: "invalid_request", details: parsed.error.flatten() };
      }
      const req = parsed.data;

      // One /execute performs exactly ONE atomic action, inside one slot.
      return withAccountMutex(req.linkedin_account_id, () => pool.run(async () => {
        const deps: RunActionDeps = {
          launcher: config.launcher,
          ...(config.sessionPath ? { sessionPath: config.sessionPath } : {}),
          ...(config.authorizeMutation ? { authorizeMutation: config.authorizeMutation } : {}),
        };
        try {
          // runAction owns the lifecycle and classifies failures by outcome certainty.
          const result = await runAction(req, deps);
          if (!result.ok && result.session_health === "ok") {
            // Both safe failures and unknown outcomes are non-success HTTP results.
            // The body, not the status alone, tells Elixir whether retry is permitted.
            reply.code(result.outcome === "outcome_unknown" ? 409 : 502);
          }
          return result;
        } catch (err) {
          const message = err instanceof Error ? err.message : String(err);
          request.log.error(
            { action: req.action, user_id: req.user_id, proxy: redact(req.proxy_url), err: message },
            "action failed",
          );
          // A failed action is NOT a re-auth and NOT a success: HTTP 502 so Elixir
          // routes it to an Oban retry, distinct from the re-auth flow. The browser
          // was already torn down by runAction's finally.
          reply.code(502);
          const failed: ExecuteFailedResponse = {
            ok: false,
            outcome: "failed_safe",
            session_health: "ok",
            failed: true,
            error: message,
            external_evidence: {
              action: req.action,
              linkedin_account_id: req.linkedin_account_id,
              action_attempt_id: req.action_attempt_id,
              target_url:
                typeof (req.params.post_url ?? req.params.profile_url) === "string"
                  ? (req.params.post_url ?? req.params.profile_url) as string
                  : null,
              browser_url: null,
              mutation_control: null,
              mutation_attempted: false,
              dry_run: req.dry_run,
            },
            events: [
              {
                event_type: "action_failed",
                payload: { action: req.action, error: message, dry_run: req.dry_run },
              },
            ],
          };
          return failed;
        }
      }));
    },
  );

  app.post(
    "/discover",
    async (
      request,
      reply,
    ): Promise<DiscoverResponse | { error: string; details: unknown }> => {
      const parsed = DiscoverRequestSchema.safeParse(request.body);
      if (!parsed.success) {
        reply.code(422);
        return { error: "invalid_request", details: parsed.error.flatten() };
      }
      const req = parsed.data;

      // One /discover runs exactly ONE read-only harvest, inside one slot — the
      // same RAM ceiling as /execute (discovery is a Chromium too).
      return pool.run(async () => {
        const deps: RunDiscoverDeps = {
          launcher: config.launcher,
          ...(config.sourcingSessionPath ? { sessionPath: config.sourcingSessionPath } : {}),
        };
        try {
          // runDiscover owns the browser lifecycle (launch -> ... -> close in finally).
          return await runDiscover(req, deps);
        } catch (err) {
          const message = err instanceof Error ? err.message : String(err);
          request.log.error(
            {
              method: req.method,
              session_id: req.session_id,
              proxy: redact(req.proxy_url),
              err: message,
            },
            "discovery failed",
          );
          // A genuine harvest failure is NOT a re-auth and NOT a success: HTTP 502
          // so Elixir/Oban retries it, distinct from the re-auth flow. The browser
          // was already torn down by runDiscover's finally.
          reply.code(502);
          return { error: "discovery_failed", details: message };
        }
      });
    },
  );

  app.post(
    "/session/validate",
    async (
      request,
      reply,
    ): Promise<SessionValidationResponse | { error: string; details: unknown }> => {
      const parsed = SessionValidationRequestSchema.safeParse(request.body);
      if (!parsed.success) {
        reply.code(422);
        return { error: "invalid_request", details: parsed.error.flatten() };
      }

      return withAccountMutex(parsed.data.linkedin_account_id, () => pool.run(async () => {
        try {
          return await runSessionValidation(parsed.data, {
            launcher: config.launcher,
            ...(config.sessionPath ? { sessionPath: config.sessionPath } : {}),
          });
        } catch (err) {
          reply.code(502);
          return {
            error: "session_validation_failed",
            details: err instanceof Error ? err.message : String(err),
          };
        }
      }));
    },
  );

  app.post(
    "/inbox/sync",
    async (request, reply): Promise<InboxSyncResponse | { error: string; details: unknown }> => {
      const parsed = InboxSyncRequestSchema.safeParse(request.body);
      if (!parsed.success) {
        reply.code(422);
        return { error: "invalid_request", details: parsed.error.flatten() };
      }

      return withAccountMutex(parsed.data.linkedin_account_id, () => pool.run(async () => {
        try {
          return await runInboxSync(parsed.data, {
            launcher: config.launcher,
            ...(config.sessionPath ? { sessionPath: config.sessionPath } : {}),
          });
        } catch (err) {
          reply.code(502);
          return { error: "inbox_sync_failed", details: err instanceof Error ? err.message : String(err) };
        }
      }));
    },
  );

  return app;
}

export async function start(config: ServerConfig = configFromEnv()) {
  // Fail closed by default: loopback only. A containerized internal-network
  // deployment may opt in (WORKER_TRUST_NETWORK=1) to bind 0.0.0.0 so a sibling
  // container (the Elixir app) reaches it as `browser:8002`; exposure is then
  // controlled by NOT publishing the port (.docs/02). Any OTHER non-loopback host
  // is still refused, even with the flag.
  const trustedInternalBind =
    process.env.WORKER_TRUST_NETWORK === "1" && config.host === "0.0.0.0";
  if (!trustedInternalBind) assertLoopbackHost(config.host);
  await ensureSessionsDir();
  const app = buildServer(config);
  await app.listen({ host: config.host, port: config.port });
  return app;
}

// Boot when run directly (not when imported by tests).
const isMain = (() => {
  try {
    return process.argv[1] !== undefined && import.meta.url === `file://${process.argv[1]}`;
  } catch {
    return false;
  }
})();

if (isMain) {
  start().catch((err) => {
    // eslint-disable-next-line no-console
    console.error("worker failed to start:", err);
    process.exit(1);
  });
}
