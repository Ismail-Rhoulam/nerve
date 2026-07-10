# 02 — Architecture

**Status:** Product contract for the automated LinkedIn MVP
**Last updated:** 2026-07-10

## System shape

Nerve is one Phoenix modular monolith plus two private language sidecars: Python
for scoring and Node/Playwright for browser execution. The sidecars provide
capabilities; they do not own business decisions or workflow state.

```text
 User control panel / Handoff inbox
                  │
                  ▼
┌─────────────────────────────────────────────────────────────┐
│ Elixir / Phoenix modular monolith                           │
│                                                             │
│ Accounts · Tenancy · LinkedInAccounts · ICP · Campaigns     │
│ Prospects · Intelligence · Scoring · Workflows · Scheduler  │
│ BrowserOps · Conversations · Handoffs · Notifications       │
│ Events · PIIGate · LLM                                      │
│                                                             │
│ OTP supervision · Oban · LiveView · PubSub                  │
└──────────────┬─────────────────────┬────────────────────────┘
               │ private HTTP        │ private job contract
      ┌────────▼────────┐    ┌───────▼────────────────┐
      │ Python scoring │    │ Node/Playwright pool   │
      │ Fit + Warmth   │    │ atomic LinkedIn ops   │
      └────────┬────────┘    └───────┬────────────────┘
               │                     │ dedicated proxy/account
      ┌────────▼─────────────────────▼────────────────┐
      │ PostgreSQL + TimescaleDB                      │
      │ Plane A: identity/operations · Plane B: events│
      └───────────────────────────────────────────────┘
```

## Domain boundaries

- **Accounts / Tenancy** — users, memberships, authorization, tenant routing,
  timezone, and RLS context.
- **LinkedInAccounts** — encrypted session state, account health, proxy binding,
  warm-up status, and automation pause state.
- **ICP** — editable target criteria, exclusions, Fit weights, and thresholds.
- **Campaigns** — offer, voice, automation policy, audience, lifecycle, and
  campaign-level stop/pause controls.
- **Prospects** — RLS-scoped identity and lifecycle records.
- **Intelligence** — profile, company, activity, posts, job openings, observed
  interests, and other permitted personalization evidence.
- **Scoring** — feature assembly and the Python Fit/Warmth client.
- **Workflows** — durable prospect state machine and next-action decisions.
- **Scheduler / ActionCap** — business windows, randomized pacing, account caps,
  warm-up restrictions, and atomic action reservations.
- **BrowserOps** — typed dispatch of atomic actions to Playwright workers.
- **Conversations** — message threads, inbound synchronization, follow-ups, and
  the automation-versus-human ownership boundary.
- **Handoffs** — tenant-configured signals, detection results, cases, assignment,
  acknowledgement, resolution, and explicit resume.
- **Notifications** — in-app and email delivery with retries and receipts.
- **LLM** — comment, personalized-message, and structured reply-classification
  pipelines.
- **Events / PIIGate** — the only append path into the PII-free Learning Plane.

Contexts access one another through public APIs. Direct cross-context schema
queries are defects.

## Canonical prospect lifecycle

```text
discovered
  → fit_scoring
    → disqualified
    → qualified
      → warming
        → outreach_eligible
          → outreach_active
            → handed_off
            → frozen
            → completed
```

Rules:

1. Discovery creates a prospect and captures enough intelligence to score Fit.
2. Fit below the tenant threshold ends the workflow without LinkedIn actions.
3. Fit-qualified prospects enter the automated warming sequence.
4. Outbound warming actions are logged but do not manufacture Warmth points;
   reciprocal signals from the prospect increase Warmth.
5. Personalized outreach requires both Fit and Warmth thresholds and any hard
   prerequisites such as connection state.
6. Every inbound reply is classified against active handoff signals before any
   follow-up is scheduled.
7. A matched signal transfers the conversation to human ownership atomically.

## Prospect workflow ownership

Each active prospect has one logical workflow, supervised by OTP and persisted
in PostgreSQL. The runtime process may come and go; the durable state is the
source of truth. It contains:

- current stage and score snapshots;
- campaign and LinkedIn account;
- next eligible action and scheduled time;
- action/message idempotency keys;
- conversation owner (`automation` or a user);
- pause/freeze/stop reason; and
- the latest handoff case, if any.

Only one executable action may exist per prospect workflow. State transitions
and job insertion occur in one database transaction.

## Browser worker model

A fixed-size worker pool is sized to concurrent actions, not user count. For
each action, a worker:

1. receives a typed action with an idempotency key;
2. loads the correct encrypted session state and dedicated proxy;
3. performs a session-health check;
4. executes one operation;
5. captures a structured result and relevant reciprocal events;
6. persists updated session state; and
7. exits or returns its slot to the pool.

Workers must not retry a non-idempotent click or message on an ambiguous result.
They report `outcome_unknown`; Elixir reconciles state before another attempt.

## Conversation and handoff flow

Users create handoff signals in the Handoff panel. A signal has a name,
description/examples, optional structured conditions, severity, assignee, and
notification policy. Example: “the prospect asks to schedule a meeting.”

For every inbound reply:

1. Conversations stores the message in Plane A.
2. Handoffs evaluates deterministic rules and the structured LLM classifier.
3. If no signal matches, the workflow may draft/schedule the next allowed reply.
4. If a signal matches, one transaction:
   - creates the handoff case with the matched signal and evidence;
   - changes conversation ownership from `automation` to `human`;
   - cancels or invalidates queued thread actions; and
   - emits `handoff_created` through the PII Gate.
5. Notifications alerts the assignee in-app immediately and by email.
6. Automation cannot touch the thread until a user explicitly resolves the case
   and chooses whether to resume, freeze, or complete it.

Opt-out, abuse, legal, and account-warning signals are hard stops even if the
tenant did not configure a custom handoff signal.

## Intelligence and LLM inputs

- **Comment:** target post, campaign voice, and safety policy.
- **Personalized message:** ICP match explanation, profile and company facts,
  recent posts/activity, job or intent signals, observed interests, prior
  engagement, conversation history, offer, and CTA. Every factual claim must be
  traceable to stored evidence.
- **Handoff classification:** inbound message, the minimum necessary thread
  context, and active tenant handoff signals.

Raw intelligence and rendered text stay in Plane A. Plane B receives only
PII-free event types, score snapshots, bands, and structural message features.

## Failure behavior

- An unhealthy session, proxy, warning, or challenge pauses the LinkedIn account.
- A scoring or LLM failure defers the action; it never bypasses a gate.
- A notification failure does not return ownership to automation; it remains a
  retryable alert while the handoff stays visible in-app.
- A deploy or crash rehydrates workflows from PostgreSQL and reconciles queued
  jobs before dispatch.
