# 07 — Automated LinkedIn MVP and Product Pilot

**Status:** Authoritative MVP scope
**Last updated:** 2026-07-10

## Product definition

Nerve is a SaaS that automates intelligent LinkedIn lead generation and outbound
for each user's target market. It discovers prospects, qualifies them against an
editable Ideal Customer Profile, warms qualified prospects through the user's
LinkedIn account, sends evidence-based personalized outreach when relationship
readiness crosses threshold, and hands the conversation to the user when a
tenant-configured signal appears.

This is an automated product MVP. It is not the previous manual “Wizard of Oz”
pilot. The pilot validates the real automation under strict safety limits.

## Primary user outcome

A user can connect LinkedIn, define who they want to reach and what business
signals require their attention, activate a campaign, and receive qualified
conversation handoffs without manually operating the warming or first-touch
outbound sequence.

## End-to-end lifecycle

1. **Onboard:** create a tenant, set timezone, connect and validate a LinkedIn
   account, assign its dedicated proxy, and complete the warm-up policy.
2. **Define ICP:** configure target titles, company profiles, industries,
   geography/language, seniority, activity, intent signals, exclusions, Fit
   weights, and qualification threshold. The ICP remains editable from its panel.
3. **Define campaign:** set offer, voice, CTA, allowed action types, follow-up
   policy, lower safety limits if desired, and activate automation.
4. **Define handoffs:** add signals, examples/conditions, confidence thresholds,
   assignees, and notification policies in the Handoff panel.
5. **Discover and enrich:** source LinkedIn prospects and collect permitted,
   provenance-backed profile, company, activity, post, job, and intent evidence.
6. **Fit-score:** disqualify prospects below threshold; move qualified prospects
   into warming.
7. **Warm automatically:** follow, react, comment, connect, and observe reciprocal
   signals according to pacing and content policy.
8. **Warmth-score:** recompute on every reciprocal signal and decay stale warmth.
9. **Reach out:** once Fit, Warmth, connection, ownership, and safety gates pass,
   generate and dispatch a personalized message. Schedule bounded follow-ups.
10. **Classify replies:** evaluate every inbound reply against system hard stops
    and the tenant's active handoff-signal versions before another action.
11. **Handoff:** on a match, stop thread automation, create and assign the case,
    notify the user, and expose the complete conversation and supporting evidence.
12. **Resolve:** the user acknowledges the handoff and explicitly completes,
    freezes, or resumes automation. Nerve records the outcome for learning.

## P0 functional requirements

### FR-1 — SaaS account and tenant isolation

- Users can register, authenticate, recover access, and operate only within
  authorized tenants.
- Every Plane A access is forced-RLS scoped and covered by isolation tests.

### FR-2 — LinkedIn account connection and health

- A user can connect one LinkedIn account, persist encrypted session state, and
  see health/proxy/warm-up status.
- Challenge, warning, restriction, or proxy mismatch pauses the account and
  notifies the user.

### FR-3 — Editable ICP

- Onboarding captures all Fit criteria, weights, hard exclusions, and threshold.
- The ICP panel supports later edits with immutable versions and score refresh.

### FR-4 — Automated discovery and intelligence

- The system can discover or import prospects and retain source provenance and
  freshness for the evidence used in scoring and personalization.
- Discovery never starts a LinkedIn warming action before Fit qualification.

### FR-5 — Fit Scoring

- Every prospect receives an explainable score against a specific ICP version.
- Only qualified prospects enter warming; hard exclusions always win.

### FR-6 — Automated warming and Warmth Scoring

- The system safely sequences permitted follow, reaction, comment, and connection
  actions through the user's account.
- Reciprocal signals update Warmth; outbound actions alone do not inflate it.
- Prospect cadence, account caps, business windows, and warm-up are enforced at
  dispatch time.

### FR-7 — Personalized outbound

- Both score thresholds and all prerequisites are mandatory.
- Messages use a provenance-backed dossier and tenant offer/voice without
  fabricating facts.
- Dispatch and follow-ups are deduplicated, bounded, and stopped on inbound reply.

### FR-8 — Configurable handoff signals

- Users can create, edit, activate, deactivate, and assign signals in a Handoff
  panel. Example: “the prospect asks to schedule a meeting.”
- Signal versions, examples, conditions, confidence, and assignee are auditable.

### FR-9 — Atomic handoff and notification

- A matched signal changes the conversation to human ownership and invalidates
  queued automation before notifications are delivered.
- The assignee receives an immediate persistent in-app notification and a
  retryable email notification.
- The handoff panel shows priority, matched signal/evidence, lead intelligence,
  full thread, age, assignee, and acknowledgement state.
- Only an explicit user resolution can resume, freeze, complete, or reassign.

### FR-10 — Control and observability

- Users can activate/pause campaigns and pause accounts immediately.
- The UI explains scores, next actions, remaining action budget, workflow state,
  conversation ownership, account health, and handoff outcomes.
- Operators can trace every external action without exposing secrets or PII in
  shared logs/events.

## MVP safety acceptance criteria

- No action below Fit or Warmth gates.
- No action outside the account's business window, cap, warm-up, or prospect
  cadence.
- No automated action in a human-owned, handed-off, frozen, completed, or
  suppressed thread.
- No duplicate message/comment/connection request after retry or restart.
- Any LinkedIn warning/restriction produces a full account stop.
- Opt-out creates suppression before any further automation.
- Every Plane B write passes the PII Gate.
- Every workflow and pending handoff recovers correctly after a deploy.

## Product pilot

Run the MVP with 1–3 design partners and real connected accounts using lower
than maximum limits. The product performs the actions; operators supervise
health, handoffs, and exceptions rather than clicking the sequence manually.

Pilot setup:

- one active ICP and campaign per partner;
- approximately 100–200 sourced prospects per partner;
- partner-authored offer, voice, and at least three handoff signals;
- verified dedicated proxy and account warm-up state; and
- a named person responsible for each handoff notification.

Pilot success measures over a cohort long enough for the 3–5-day cadence:

| Metric | Initial pass target |
|---|---:|
| Fit-qualified prospects with explanation/provenance | 100% |
| Connection acceptance rate | ≥30% |
| Qualified prospects crossing Warmth threshold | ≥15% |
| Reply rate on personalized outbound | ≥15% |
| Configured handoff precision after user review | ≥80% |
| Median handoff notification creation latency | <60 seconds after synced reply |
| Duplicate external actions/messages | 0 |
| Actions after handoff or opt-out | 0 |
| LinkedIn account warnings/restrictions | 0 |

These are initial hypotheses, not promises. Record cohort dates, denominators,
ICP/campaign versions, and corrections so results can change scoring and product
policy rather than become vanity metrics.

## Explicitly outside MVP

- email or other outbound channels;
- CRM, Slack, Teams, calendar, and broad third-party integrations;
- autonomous meeting booking or closing after handoff;
- trained ML replacing the initial explainable Fit/Warmth rules;
- advanced team roles, billing sophistication, white-labeling, or enterprise SSO;
- multi-region cells, Kubernetes, predictive browser prewarming, or a separate
  analytics warehouse; and
- automatic restart after a human handoff, warning, restriction, or opt-out.

## MVP completion gate

The MVP is complete only when all P0 requirements and safety acceptance criteria
pass in an integrated environment with a real LinkedIn test account, a real
proxy, restart/retry tests, and an end-to-end scenario:

```text
ICP configured → prospect discovered → Fit qualified → automated warming
→ reciprocal signal → Warmth qualified → personalized message sent
→ meeting-request reply synced → configured signal matched
→ automation stopped → user notified → handoff acknowledged
```

A green unit-test suite without this integrated lifecycle is not an MVP pass.
