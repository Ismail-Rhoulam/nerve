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
3. Configure an offer, voice, call to action, and action policy. Follow-up
   execution remains a pending MVP item.
4. Define the reply signals that must transfer control to a human.
5. Discover prospects and retain provenance for collected evidence.
6. Calculate Fit and disqualify prospects below the threshold.
7. Warm qualified prospects with paced follow, reaction, comment, and
   connection actions.
8. Recalculate Warmth from reciprocal prospect signals, not from Nerve's own
   outbound actions.
9. Generate and dispatch personalized outreach after every gate passes.
10. Synchronize replies, stop thread automation, classify the reply, and create
    a handoff when a configured signal matches.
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
- Human-owned, handed-off, frozen, or completed threads cannot be touched by
  automation. Durable suppression for mandatory opt-outs is not implemented yet.
- Learning events pass through the PII Gate before entering the shared plane.

## Current implementation

Implemented and covered by automated tests:

- tenant-scoped authentication and forced-RLS isolation;
- encrypted LinkedIn account/session material synchronized to Playwright,
  dedicated proxy egress verification, health, pause, and re-auth-required state;
- versioned ICP configuration and explainable Fit/Warmth scoring;
- discovery and provenance-backed prospect intelligence;
- campaigns, durable prospect workflows, scheduling, quotas, and idempotent
  browser action attempts;
- durable resumable inbound processing with mandatory hard stops and suppressions;
- provenance-bound content policy and approval integrity for comments and messages;
- randomized persisted 3-5 day follow-ups, period-safe quota reconciliation, and
  authoritative recovery after externally successful actions;
- versioned structured handoff signals, reassignment history, complete case context,
  atomic ownership transfer, and durable notification escalation;
- account-specific proxy-provider routes and ownership-specific browser verification;
- Phoenix operator screens, Python scoring/PII sidecar, Playwright worker, and
  Docker deployment stack.

Still required before the product can be described as MVP-complete:

- the full integrated pilot with a real LinkedIn test account, dedicated proxy,
  restart/retry checks, and zero duplicate or post-handoff actions. The repository
  includes a fail-closed two-account egress verifier and the pilot runbook in
  `.docs/08-pr-7-verification.md`; only real credentials can produce acceptance evidence.

Re-authentication is currently operator-assisted: capture a fresh Playwright
`storageState` for the expected LinkedIn identity, paste it into the account's
connection material, save, and run validation. Validation checks the current
LinkedIn identity and dedicated proxy egress before reactivating the account.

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
