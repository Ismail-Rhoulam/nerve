# 05 — Automation Safety and Scheduling

**Status:** Product contract for the automated LinkedIn MVP
**Last updated:** 2026-07-10

Nerve acts through a user's real LinkedIn account. Account protection,
conversation ownership, consent, and duplicate prevention are hard invariants,
not optional quality improvements.

## Non-negotiable invariants

1. Actions dispatch only inside the LinkedIn account owner's configured local
   business window; default **08:00–19:00**.
2. A system hard ceiling of **30 LinkedIn actions per account per day** cannot be
   raised by tenant settings.
3. Connection requests have a hard ceiling of **20 per account per week**.
4. New or reconnected accounts follow a four-week warm-up ramp.
5. Every LinkedIn account uses one dedicated stable residential/ISP proxy.
6. Per prospect, at most one warming/outbound action occurs every randomized
   3–5 days unless the action is a direct response in a human-owned thread.
7. Fit and Warmth gates are evaluated immediately before outbound dispatch.
8. A human-owned, handed-off, opted-out, frozen, or completed thread cannot be
   touched by automation.
9. A warning, challenge, restriction, proxy mismatch, or unhealthy session
   pauses the entire LinkedIn account before any further action.
10. No non-idempotent action is blindly retried after an ambiguous browser result.

Tenant policy may set lower limits or require per-action review. It can never
weaken these ceilings. In the default automated MVP, campaign activation is the
authorization to dispatch actions that pass all gates; per-action approval is
an optional stricter mode rather than a requirement for automation to function.

## Campaign and account control

- The user explicitly activates a campaign and can pause it immediately.
- Disconnecting LinkedIn, losing proxy health, or entering a challenge pauses
  every campaign on that account.
- Account-level pause wins over campaign and prospect state.
- Resuming after a warning/challenge requires a successful health check and an
  explicit user action; scheduled work is recalculated, not released in a burst.

## Atomic action-cap enforcement

Every browser action reserves budget through one authoritative account-level
coordinator backed by PostgreSQL. Reservation, workflow transition, and Oban job
creation are transactional.

- Counters survive application restarts and deploys.
- Daily and weekly windows use the account owner's timezone.
- Expired or cancelled reservations are reconciled explicitly.
- Oban queue/rate limits provide a second durable bound.
- Action history and remaining budget are visible in the product.

The coordinator is per LinkedIn account, not merely per tenant: one tenant may
have multiple users and accounts with separate risk surfaces.

## Safe scheduling and worker capacity

The scheduler combines timezone, business window, warm-up limit, remaining
budget, prospect cadence, worker capacity, and randomized delay. If an action
cannot complete safely before its window closes, defer it. Never fire late or
compress missed work into the next window.

Size the Playwright pool for the busiest concurrent action period:

```text
worker slots ≈ peak actions per hour ÷ safe completed actions per slot per hour
               × 1.3–1.5 safety margin
```

Queue depth, oldest eligible action age, slot utilization, and missed-window
count are required operational metrics.

## Content and personalization safety

Before automated comment or message dispatch:

- validate generated output against its schema and campaign policy;
- reject unsupported facts, sensitive-attribute inference, prohibited language,
  or missing source evidence;
- ensure the targeted post/profile still exists and belongs to the prospect;
- confirm Fit/Warmth and conversation ownership have not changed; and
- claim the unique action/message idempotency key.

If validation fails, skip or send to review. Never degrade to a generic message
that bypasses the personalization contract.

## Reply, handoff, and opt-out safety

Inbox synchronization has priority over scheduled follow-ups. Once an inbound
reply is observed, the conversation is locked until classification completes.

On a handoff match, one transaction changes ownership to human, cancels queued
thread actions, creates the case, and schedules notifications. Notification
delivery may retry; thread automation may not resume automatically.

Opt-out and negative-consent language creates a permanent suppression record for
the required scope. Handoff dismissal cannot override that suppression.

## Browser idempotency and reconciliation

Every action carries a unique key based on account, prospect, workflow stage,
and action generation. Before execution, workers confirm no successful attempt
already exists. Results are:

- `succeeded` — persist external evidence and emit the event;
- `failed_safe` — no external effect; eligible for bounded retry;
- `outcome_unknown` — possible external effect; stop and reconcile manually or
  through read-after-write inspection before retrying.

Messages, comments, and connection requests must never be automatically retried
from `outcome_unknown`.

## Required safety alarms

Immediate in-app and email notification for:

- LinkedIn challenge, warning, or restriction;
- proxy identity change or session-health failure;
- action-cap or cadence invariant violation attempt;
- duplicate-action detection;
- PII Gate rejection; and
- handoff notification delivery exhaustion.

Account warnings and restrictions target zero. Any occurrence requires a full
account stop and incident review before explicit resume.
