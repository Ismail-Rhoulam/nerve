# 04 — Scoring and Decisioning

**Status:** Product contract for the automated LinkedIn MVP
**Last updated:** 2026-07-10

Nerve has two scoring systems and one separate reply-decision system. They must
not be collapsed:

- **Fit Score:** should this tenant spend its LinkedIn action budget on this
  prospect?
- **Warmth Score:** has reciprocal engagement made this qualified prospect ready
  for direct outreach?
- **Handoff detection:** does this reply match a tenant-configured reason for a
  human to own the conversation?

Fit gates warming. Fit plus Warmth gate outbound. Handoff detection terminates
automation ownership of a live thread.

## 1. Fit Score — tenant-specific qualification

The user defines the target in onboarding and edits it later in the ICP panel.
Every score references an immutable ICP version so changes are auditable.

Default 0–100 rule set:

| Signal | Default weight | Tenant control |
|---|---:|---|
| Role/title taxonomy | 25 | desired titles, synonyms, exclusions |
| Company-size band | 15 | target ranges |
| Industry | 15 | include/exclude list |
| Geography and language | 10 | weighted or hard filter |
| Seniority | 15 | target levels |
| LinkedIn activity | 10 | freshness and minimum activity |
| Intent signals | 10 | hiring, funding, stated pain, job/company events |

Defaults are starting values, not universal truth. Tenants can configure
criteria, weights, hard exclusions, and threshold while the system preserves a
valid 0–100 model.

Default decisions:

- **≥70:** Fit-qualified; enter automated warming.
- **50–69:** hold or low-priority review according to campaign policy.
- **<50 or a hard exclusion:** disqualify; spend no LinkedIn actions.

Every result returns score, band, ICP version, feature values, missing-data
flags, and a human-readable explanation. Missing evidence must not be invented.
Refresh Fit when the ICP changes or source intelligence becomes stale.

## 2. Warmth Score — reciprocal relationship readiness

Warmth is event-driven and starts only after Fit qualification. Nerve's outbound
warming actions advance the sequence but do not grant Warmth by themselves.
Points come from the prospect's observable response.

Default event weights:

| Reciprocal signal | Default points |
|---|---:|
| Accepted connection request | +25 |
| Replied to Nerve's comment | +20 |
| Commented on the user's content | +20 |
| Viewed the user's profile | +15 |
| Reacted to the user's content | +10 |
| Followed the user/company | +10 |
| Liked/reacted to Nerve's comment | +5 |
| Connection pending more than 21 days | −15 |

Warmth decays by **10 points per 14 days without a new reciprocal signal**, with
a floor of zero. Weights, thresholds, and decay are versioned configuration and
may later be optimized from outcome data.

Default decisions:

- **Warmth ≥40, Fit-qualified, and connected:** personalized outbound eligible.
- **Warmth ≥60:** priority outbound within the next safe action window.
- **Two outbound messages without a reply:** freeze the prospect for 60 days and
  reset Warmth to zero.
- **Opt-out or negative hard-stop signal:** stop permanently for that campaign
  and suppress future outreach according to tenant policy.

No Fit score can bypass Warmth. No Warmth score can rescue a Fit-disqualified
prospect.

## 3. Automated warming sequence

The default progression is:

1. follow;
2. react to a relevant recent post;
3. generate and post a relevant comment when the content-policy gate passes;
4. send a connection request;
5. observe reciprocal signals and recompute Warmth.

Per prospect, allow at most one LinkedIn action every randomized 3–5 days.
Actions with no appropriate target content are skipped, not forced. A campaign
may omit an action type, but it cannot skip the Fit and Warmth gates.

## 4. Personalized outbound

When both scores and prerequisites pass, the workflow assembles a factual
dossier from the prospect's profile, company, recent activity, posts, job
signals, observed interests/reactions, prior engagement, conversation history,
and the tenant's offer and voice.

The generated message must:

- reference only facts with stored provenance;
- explain or reflect the relevant earned interaction;
- avoid unsupported claims and sensitive-attribute inference;
- comply with length, tone, CTA, and prohibited-content policy; and
- pass the account action budget and idempotency gates before dispatch.

Follow-ups use the same gates and stop immediately on any inbound reply until
reply classification completes.

## 5. Configurable handoff decisioning

Handoff signals are defined by the tenant in the Handoff panel. Examples include
meeting requests, pricing questions, demo interest, procurement/legal questions,
or any phrase/intent the user wants to own.

Detection combines:

- deterministic rules for explicit phrases or structured conditions; and
- a schema-constrained LLM classifier for semantic intent.

A detection returns signal ID/version, confidence, matched evidence, and model
version. At or above the signal threshold, the decision is not advisory:
conversation ownership changes to `human`, queued automation is invalidated, a
handoff case is created, and the assignee is notified. Low-confidence cases can
enter a review queue but cannot trigger an automated reply until resolved.

Opt-out, abuse, legal threat, and LinkedIn account warnings are system hard
stops independent of tenant configuration.

## 6. Learning path and success metrics

MVP uses explainable rules because no trustworthy training set exists yet. Log
features, versions, decisions, actions, reciprocal events, replies, handoffs,
meetings, and outcomes through the PII Gate.

After at least 2,000–3,000 labeled outcomes with adequate tenant diversity,
evaluate a simple calibrated model against the rules baseline. Promotion
requires better out-of-sample qualification or reply performance without worse
account-safety or fairness metrics.

Measure:

- Fit qualification rate and downstream reply rate by Fit band;
- connection acceptance and Warmth-threshold crossing rate;
- reply and positive-reply rate per outbound message;
- handoff precision, recall from user corrections, and time to acknowledgement;
- meetings/SQLs per 100 Fit-qualified prospects; and
- warnings, restrictions, duplicate actions, and opt-out violations (target 0).
