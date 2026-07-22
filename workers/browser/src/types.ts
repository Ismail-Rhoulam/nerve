/**
 * types.ts — the HTTP contract between Elixir `BrowserOps` and this worker.
 *
 * These zod schemas are the single source of truth for request/response shape.
 * The worker is THIN: it validates, performs exactly one atomic browser action,
 * and reports events. No cap/window/cadence logic lives here — that is Elixir's
 * job (see .docs/05-safety.md). A schema-invalid request is a 422, never a guess.
 */

import { z } from "zod";

const LinkedInProfileUrlSchema = z
  .string()
  .url()
  .max(500)
  .refine((value) => {
    const url = new URL(value);
    return ["linkedin.com", "www.linkedin.com"].includes(url.hostname.toLowerCase()) &&
      /^\/in\/[^/?#]+\/?$/.test(url.pathname);
  }, "expected a canonical LinkedIn profile URL");

const ProxyUrlSchema = z
  .string()
  .url()
  .max(2048)
  .refine((value) => ["http:", "https:", "socks5:"].includes(new URL(value).protocol), {
    message: "unsupported proxy scheme",
  })
  .refine((value) => hasExplicitPort(value), {
    message: "proxy URL must include an explicit port",
  });

function hasExplicitPort(value: string): boolean {
  const authority = value.split("://", 2)[1]?.split(/[/?#]/, 1)[0] ?? "";
  const hostPort = authority.includes("@") ? authority.slice(authority.lastIndexOf("@") + 1) : authority;
  return /^\[[^\]]+\]:\d+$/.test(hostPort) || /:\d+$/.test(hostPort);
}

export const StorageStateSchema = z
  .object({
    cookies: z.array(z.record(z.string(), z.unknown())).max(5_000),
    origins: z.array(z.record(z.string(), z.unknown())).max(1_000),
  })
  .strict();
export type StorageState = z.infer<typeof StorageStateSchema>;

/** The atomic actions the worker can perform. One /execute call = one action. */
export const ActionSchema = z.enum([
  "profile_view",
  "follow",
  "like",
  "comment",
  "connection_request",
  "message",
]);
export type Action = z.infer<typeof ActionSchema>;

/**
 * Action-specific params. Elixir assembles these; the worker only consumes them.
 * Kept permissive at the envelope level (passthrough) so a new param does not
 * require a worker deploy, but the fields each action reads are validated inside
 * the action module (see resolveTarget / requireField in actions/*).
 */
export const ParamsSchema = z
  .object({
    /** Canonical LinkedIn profile URL — used by profile_view, follow, connection_request. */
    profile_url: LinkedInProfileUrlSchema.optional(),
    /** Authenticated actor whose newly-created content must be observed after mutation. */
    actor_profile_url: LinkedInProfileUrlSchema.optional(),
    /** Owner of the post targeted by a comment. Must match the rendered post author. */
    target_owner_profile_url: LinkedInProfileUrlSchema.optional(),
    /** Canonical LinkedIn post/activity URL — used by like, comment. */
    post_url: z.string().url().optional(),
    /** Already-human-approved comment text. The worker only types it; never drafts. */
    comment_body: z.string().min(1).max(3000).optional(),
    /** Optional connection-request note (also human-approved upstream). */
    note: z.string().max(300).optional(),
    /**
     * Elixir-decided base safety delay (ms) applied (with jitter) before the act.
     * The worker honors it; it does NOT compute pacing. Bounded to keep a single
     * action inside its window — Elixir owns the real randomized spacing.
     */
    delay_ms: z.number().int().min(0).max(120_000).optional(),
    /**
     * Geo emulation that MUST match the proxy's geography (a US IP with
     * Europe/Berlin is the inconsistency that flags accounts). Elixir derives
     * this from the proxy assignment; the worker never hardcodes it.
     */
    locale: z.string().min(2).max(35).optional(),
    timezone_id: z.string().min(1).max(64).optional(),
  })
  .passthrough();
export type Params = z.infer<typeof ParamsSchema>;

/**
 * POST /execute request body. `proxy_url` is the gateway endpoint that pins this
 * user's dedicated residential IP (never shared across users). `dry_run` does
 * everything except the final mutating click — for the pilot / Wizard-of-Oz.
 */
export const ExecuteRequestSchema = z.object({
  action: ActionSchema,
  user_id: z.string().min(1),
  linkedin_account_id: z.string().min(1),
  action_attempt_id: z.string().min(1),
  idempotency_key: z.string().min(1).max(255),
  params: ParamsSchema.default({}),
  proxy_url: ProxyUrlSchema,
  storage_state: StorageStateSchema,
  locale: z.string().min(2).max(35),
  timezone_id: z.string().min(1).max(64),
  connection_version: z.number().int().positive(),
  expected_egress_ip: z.string().ip(),
  expected_proxy_fingerprint: z.string().regex(/^[0-9a-f]{64}$/),
  execute_before: z.string().datetime({ offset: true }),
  authorization_token: z.string().min(32).max(4096),
  dry_run: z.boolean().default(false),
});
export type ExecuteRequest = z.infer<typeof ExecuteRequestSchema>;

/** Session-health verdict produced by the health-check before any action runs. */
export const SessionHealthSchema = z.enum(["ok", "expired", "challenged", "restricted"]);
export type SessionHealth = z.infer<typeof SessionHealthSchema>;

/** A Plane-B-bound event the worker emits for Elixir to persist (after the PII Gate). */
export interface WorkerEvent {
  event_type: string;
  payload: Record<string, unknown>;
}

export const ActionResultSchema = z.enum(["succeeded", "failed_safe", "outcome_unknown"]);
export type ActionResult = z.infer<typeof ActionResultSchema>;

/** Structured Plane-A evidence used by Elixir to reconcile an action attempt. */
export interface ExternalEvidence {
  action: Action;
  linkedin_account_id: string;
  action_attempt_id: string;
  target_url: string | null;
  browser_url: string | null;
  mutation_control: string | null;
  mutation_attempted: boolean;
  read_after_write_verified?: boolean;
  already_completed?: boolean;
  dry_run: boolean;
  egress_ip?: string;
  egress_timezone?: string;
  proxy_fingerprint?: string;
  connection_version?: number;
  external_reference?: string;
  verified_at?: string;
  verification_scope?: string;
  completion_kind?: string;
}

/** Success response: the action ran (or was simulated under dry_run). */
export interface ExecuteOkResponse {
  ok: true;
  outcome: "succeeded";
  session_health: "ok";
  result: Record<string, unknown>;
  external_evidence: ExternalEvidence;
  events: WorkerEvent[];
  storage_state: StorageState;
}

/**
 * Re-auth response: the hydrated session was expired/challenged. NO action was
 * taken and NO state was mutated — Elixir routes to the graceful re-auth path.
 */
export interface ExecuteReauthResponse {
  ok: false;
  outcome: "failed_safe";
  session_health: "expired" | "challenged" | "restricted";
  reauth_required: true;
  external_evidence: ExternalEvidence;
}

export type ExecuteResponse = ExecuteOkResponse | ExecuteReauthResponse | ExecuteFailedResponse;

export const InboxSyncRequestSchema = z.object({
  linkedin_account_id: z.string().min(1),
  proxy_url: ProxyUrlSchema,
  storage_state: StorageStateSchema,
  locale: z.string().min(2).max(35),
  timezone_id: z.string().min(1).max(64),
  connection_version: z.number().int().positive(),
  expected_egress_ip: z.string().ip(),
  expected_proxy_fingerprint: z.string().regex(/^[0-9a-f]{64}$/),
  max_threads: z.number().int().min(1).max(100).default(25),
});
export type InboxSyncRequest = z.infer<typeof InboxSyncRequestSchema>;

export interface InboxMessage {
  external_ref: string;
  participant_profile_url: string;
  body: string;
  occurred_at: string;
}

export type InboxSyncResponse =
  | {
      ok: true;
      session_health: "ok";
      messages: InboxMessage[];
      storage_state: StorageState;
      egress_ip: string;
      egress_timezone: string;
      proxy_fingerprint: string;
      connection_version: number;
    }
  | { ok: false; session_health: "expired" | "challenged" | "restricted"; reauth_required: true };

export const SessionValidationRequestSchema = z.object({
  linkedin_account_id: z.string().min(1).max(128),
  storage_state: StorageStateSchema,
  proxy_url: ProxyUrlSchema,
  expected_profile_url: LinkedInProfileUrlSchema,
  expected_proxy_fingerprint: z.string().length(64).nullable().optional(),
  expected_egress_ip: z.string().max(64).nullable().optional(),
  locale: z.string().min(2).max(35),
  timezone_id: z.string().min(1).max(64),
  connection_version: z.number().int().positive(),
});
export type SessionValidationRequest = z.infer<typeof SessionValidationRequestSchema>;

export type SessionValidationResponse =
  | {
      ok: true;
      session_health: "ok";
      authenticated_profile_url: string;
      profile_identifier: string;
      egress_ip: string;
      egress_timezone: string;
      egress_country: string | null;
      proxy_fingerprint: string;
      connection_version: number;
      storage_state: StorageState;
    }
  | {
      ok: false;
      session_health: SessionHealth;
      error: string;
      reauth_required?: true;
    };

/**
 * Action-failure response. `failed_safe` (HTTP 502) permits policy-controlled
 * upstream retry because no mutation was attempted. `outcome_unknown` (HTTP 409)
 * MUST be reconciled and never blindly retried because LinkedIn may have applied it.
 */
export interface ExecuteFailedResponse {
  ok: false;
  outcome: "failed_safe" | "outcome_unknown";
  session_health: "ok";
  failed: true;
  error: string;
  external_evidence: ExternalEvidence;
  events: WorkerEvent[];
}

/* ────────────────────────────────────────────────────────────────────────────
 * Discovery (sourcing seam) — POST /discover
 *
 * Discovery is READ-ONLY: it navigates LinkedIn under a SEPARATE sourcing
 * identity (its own storageState) and a SEPARATE rotating-residential proxy
 * (.docs/06 — prospect gathering NEVER uses the per-user warming session/proxy),
 * harvests PUBLIC profile fields off a result/engagement surface, and returns
 * candidates. It NEVER clicks a mutating control, never scores, never dedups —
 * all of that is Elixir's job (.docs/03, .docs/04). The worker stays thin.
 * ──────────────────────────────────────────────────────────────────────────── */

/** The three sourcing surfaces the worker can harvest. */
export const DiscoverMethodSchema = z.enum(["post_engagers", "account_activity", "people_search"]);
export type DiscoverMethod = z.infer<typeof DiscoverMethodSchema>;

/** Which engagement lists to harvest for `post_engagers`. */
export const EngagerIncludeSchema = z.enum(["commenters", "reactors"]);
export type EngagerInclude = z.infer<typeof EngagerIncludeSchema>;

/** `post_engagers` params — a single post URL → its commenters and/or reactors. */
export const PostEngagersParamsSchema = z.object({
  post_url: z.string().url(),
  include: z.array(EngagerIncludeSchema).min(1).default(["commenters", "reactors"]),
});
export type PostEngagersParams = z.infer<typeof PostEngagersParamsSchema>;

/** `account_activity` params — an account's recent posts → the people who engaged. */
export const AccountActivityParamsSchema = z.object({
  account_url: z.string().url(),
  /** How many recent posts to inspect. Surgical, low volume — bounded hard. */
  max_posts: z.number().int().min(1).max(20).default(3),
});
export type AccountActivityParams = z.infer<typeof AccountActivityParamsSchema>;

/** Free-text + structured ICP filters for `people_search`. */
export const PeopleSearchFiltersSchema = z
  .object({
    title: z.array(z.string()).default([]),
    industry: z.array(z.string()).default([]),
    geo: z.array(z.string()).default([]),
    company_size: z.array(z.string()).default([]),
  })
  .default({});
export type PeopleSearchFilters = z.infer<typeof PeopleSearchFiltersSchema>;

/** `people_search` params — keywords + filters that map onto LinkedIn search facets. */
export const PeopleSearchParamsSchema = z.object({
  keywords: z.string().min(1),
  filters: PeopleSearchFiltersSchema,
});
export type PeopleSearchParams = z.infer<typeof PeopleSearchParamsSchema>;

/**
 * Discriminated union on `method`, so each method validates its OWN params shape.
 * A body whose params don't match its method is a 422, never a guess.
 */
export const DiscoverRequestSchema = z.discriminatedUnion("method", [
  z.object({
    method: z.literal("post_engagers"),
    session_id: z.string().min(1),
    proxy_url: z.string().min(1),
    params: PostEngagersParamsSchema,
    max: z.number().int().min(1).max(500).default(50),
    dry_run: z.boolean().default(false),
  }),
  z.object({
    method: z.literal("account_activity"),
    session_id: z.string().min(1),
    proxy_url: z.string().min(1),
    params: AccountActivityParamsSchema,
    max: z.number().int().min(1).max(500).default(50),
    dry_run: z.boolean().default(false),
  }),
  z.object({
    method: z.literal("people_search"),
    session_id: z.string().min(1),
    proxy_url: z.string().min(1),
    params: PeopleSearchParamsSchema,
    max: z.number().int().min(1).max(500).default(50),
    dry_run: z.boolean().default(false),
  }),
]);
export type DiscoverRequest = z.infer<typeof DiscoverRequestSchema>;

/** The signal that explains WHY a candidate surfaced (Elixir scores on this). */
export const CandidateSignalTypeSchema = z.enum(["commented", "reacted", "posted", "search_match"]);
export type CandidateSignalType = z.infer<typeof CandidateSignalTypeSchema>;

export interface CandidateSignal {
  type: CandidateSignalType;
  /** The post/account/search URL the candidate surfaced from (provenance). */
  source_url: string | null;
  /** Free-text detail (e.g. the reaction kind, or the search facet matched). */
  detail: string | null;
}

/**
 * A harvested candidate. PUBLIC profile fields ONLY — the worker carries no
 * scores and no dedup state (Elixir's Prospects/Scoring contexts own those).
 * Every field except linkedin_url is nullable: the public surface is partial and
 * the worker reports what it could read rather than fabricating.
 */
export interface Candidate {
  linkedin_url: string;
  full_name: string | null;
  headline: string | null;
  title: string | null;
  company: string | null;
  location: string | null;
  signal: CandidateSignal;
}

/** Success response: the sourcing session was healthy and candidates were harvested. */
export interface DiscoverOkResponse {
  ok: true;
  session_health: "ok";
  candidates: Candidate[];
  /** Opaque pagination cursor for the next page, or null when exhausted/capped. */
  next_cursor: string | null;
}

/**
 * Re-auth response: the sourcing session was expired/challenged. NO scrape was
 * performed and NO state mutated — Elixir routes the sourcing identity to re-auth.
 */
export interface DiscoverReauthResponse {
  ok: false;
  session_health: "expired" | "challenged" | "restricted";
  reauth_required: true;
}

export type DiscoverResponse = DiscoverOkResponse | DiscoverReauthResponse;

/** GET /metrics — the two numbers .docs/05-safety.md mandates from day one. */
export interface MetricsResponse {
  queue_depth: number;
  slot_utilization: number;
  slots_total: number;
  slots_busy: number;
}

/** GET /health. */
export interface HealthResponse {
  status: "ok";
  slots: number;
}
