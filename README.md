# Nerve

Nerve is an intent-based LinkedIn lead generation platform. It discovers
prospects, qualifies them against an editable Ideal Customer Profile (ICP),
warms qualified relationships through controlled LinkedIn actions, sends
evidence-backed outreach when the prospect is ready, and hands qualified
conversations to a human.

Status: automated LinkedIn MVP in development. The authoritative product scope
is defined in [`.docs/07-pilot.md`](.docs/07-pilot.md).

## Product outcome

A user can connect a LinkedIn account, define a target market and handoff
signals, activate a campaign, and supervise qualified conversation handoffs.
Nerve performs eligible warming and first-touch actions automatically under
strict account, campaign, prospect, and conversation safety gates.

## How the lifecycle works

1. Connect and validate a LinkedIn account with a dedicated stable proxy.
2. Define the ICP, Fit weights, exclusions, and qualification threshold.
3. Configure an offer, voice, call to action, action policy, and follow-ups.
4. Define the reply signals that must transfer control to a human.
5. Discover prospects and retain provenance for collected evidence.
6. Calculate Fit and disqualify prospects below the threshold.
7. Warm qualified prospects with paced follow, reaction, comment, and
   connection actions.
8. Recalculate Warmth from reciprocal prospect signals, not from Nerve's own
   outbound actions.
9. Generate and dispatch personalized outreach after every gate passes.
10. Synchronize replies, stop thread automation, classify the reply, and create
    a handoff when a configured or mandatory safety signal matches.
11. Let the assigned user acknowledge the case and explicitly resume, freeze,
    or complete the workflow.

## Scores

| Score | Meaning |
|---|---|
| Fit | How closely the prospect matches the tenant's ICP. |
| Warmth | How ready the relationship is, based on reciprocal engagement and timing. |

Fit and Warmth are explainable rule-based scores in the MVP. The hosted LLM is
used only for bounded language tasks such as personalization and structured
reply classification. It does not replace either score.

## Architecture

- Elixir, Phoenix, LiveView, OTP, and Oban own product decisions, durable
  workflows, scheduling, and the operator interface.
- PostgreSQL and TimescaleDB store tenant data, workflow state, jobs, and the
  append-only PII-free learning event log.
- A Python/FastAPI sidecar calculates Fit and Warmth and enforces the PII Gate.
- A Node/TypeScript Playwright worker pool performs one typed LinkedIn browser
  operation at a time.
- Docker Compose runs the stack; Caddy terminates HTTP and HTTPS traffic.

## Safety model

- Every operational table is tenant-scoped with forced Row-Level Security.
- LinkedIn session state and sensitive fields are encrypted at rest.
- Actions require a healthy account, stable proxy, active campaign, valid
  business window, remaining quota, prospect cadence, and eligible workflow.
- Messages, comments, and connection requests use idempotency keys to prevent
  duplicates after retry or restart.
- Ambiguous browser outcomes pause automation instead of retrying blindly.
- An inbound reply halts queued thread actions before classification.
- Human-owned, handed-off, frozen, completed, or suppressed threads cannot be
  touched by automation.
- Learning events pass through the PII Gate before entering the shared plane.

## Current implementation

Implemented and covered by automated tests:

- tenant-scoped authentication and forced-RLS isolation;
- encrypted LinkedIn account, session, proxy, health, pause, and re-auth state;
- versioned ICP configuration and explainable Fit/Warmth scoring;
- discovery and provenance-backed prospect intelligence;
- campaigns, durable prospect workflows, scheduling, quotas, and idempotent
  browser action attempts;
- message review mode, inbox synchronization, configurable handoff signals,
  atomic ownership transfer, and notifications;
- Phoenix operator screens, Python scoring/PII sidecar, Playwright worker, and
  Docker deployment stack.

The MVP is not complete until the full lifecycle passes in an integrated pilot
with a real LinkedIn test account, a real dedicated proxy, restart/retry checks,
and zero duplicate or post-handoff actions.

## Outside the MVP

CRM integrations, Slack/Teams/calendar integrations, advanced enterprise roles,
billing sophistication, trained ML models, Kubernetes, and multi-region hosting
are intentionally outside the current MVP contract.

## Local verification

```powershell
mix test
cd workers/browser
npm test
cd ../..
docker compose exec -T sidecar pytest -q
```

## License

Proprietary. All rights reserved.
