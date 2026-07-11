# 03 — Data Model

**Status:** Product contract for the automated LinkedIn MVP
**Last updated:** 2026-07-10

## Data boundary

Every interaction becomes learning signal, but PII must never enter the shared
Learning Plane.

- **Plane A — Identity and Operations:** tenant-scoped PII, LinkedIn sessions,
  prospect intelligence, rendered content, conversations, and handoffs. Forced
  Row-Level Security (RLS) applies.
- **Plane B — Learning:** append-only, PII-free events and structural features
  used for scoring evaluation and future training.

The PII Gate is the only write path from application domains to Plane B.

## Plane A — tenant-scoped operational data

Every Plane A table carries `tenant_id`, has RLS enabled and forced, and is
queried only after setting the database tenant context. The application role
must never have `BYPASSRLS`. CI fails if a Plane A table lacks the required
policy.

Sensitive fields and Playwright `storageState` are encrypted with keys separated
from the database. Secrets never enter logs or events.

### Core entities

#### `users`, `memberships`, and `tenants`

Authentication, tenant membership, role, timezone, notification preferences,
and data-sharing/retention policy. A user may control one or more LinkedIn
accounts only when authorized by membership policy.

#### `linkedin_accounts`

| field | purpose |
|---|---|
| `user_id`, `tenant_id` | ownership and RLS boundary |
| `encrypted_storage_state` | authenticated Playwright session |
| `proxy_assignment_id` | dedicated stable egress |
| `status` | `connecting`, `healthy`, `paused`, `challenged`, `restricted` |
| `warmup_started_on` | enforced pacing ramp |
| `last_health_check_at` | dispatch prerequisite |
| `paused_at`, `pause_reason` | global account stop state |

#### `icp_profiles`

Versioned and editable criteria: target titles/synonyms, industries, company-size
bands, geographies, languages, seniority, activity, intent signals, exclusions,
hard filters, Fit weights, and Fit threshold. Workflows retain the ICP version
used for their score.

#### `campaigns`

The active ICP version, LinkedIn account, offer, voice, CTA, action policy,
follow-up policy, safety settings within system ceilings, status, and activation
timestamps. Campaign activation is the user's authorization for eligible actions
to dispatch automatically.

#### `prospects` and `prospect_intelligence`

`prospects` holds lifecycle, encrypted identity, LinkedIn URL, company, score
snapshots, qualification state, connection state, and HMAC `prospect_ref`.
`prospect_intelligence` stores sourced facts and evidence: profile fields,
activity, posts, company/job signals, observed interests and reactions, source
URL/type, capture time, and freshness. Facts used in generated copy must retain
provenance.

The tenant-keyed HMAC is the only prospect identifier allowed in Plane B. The
same person in two tenants produces unlinkable references.

#### `workflow_states` and `action_attempts`

Durable stage, next-action time, ownership, pause/freeze reason, score versions,
and optimistic-lock version. Each action attempt has a unique idempotency key,
kind, scheduled/started/completed timestamps, structured outcome, and browser
evidence reference. An ambiguous result blocks automatic retry until reconciled.

#### `conversations` and `messages`

Conversation ownership (`automation` or `human`), assigned user, channel,
workflow linkage, last inbound/outbound time, and stop state. Messages contain
encrypted rendered bodies, direction, LinkedIn message reference, generation
trace, delivery status, and deduplication key. Rendered text never enters Plane B.

#### `handoff_signals`

| field | purpose |
|---|---|
| `name` | user-facing signal, e.g. “meeting requested” |
| `description`, `examples` | classifier intent and representative language |
| `conditions` | optional deterministic rules |
| `confidence_threshold` | minimum classifier confidence |
| `severity` | priority and notification urgency |
| `assignee_user_id` | default owner |
| `notification_policy` | in-app/email destinations and escalation |
| `active`, `version` | lifecycle and auditability |

#### `handoff_cases` and `notification_deliveries`

A handoff case records the conversation, matched signal/version, evidence,
confidence, assignee, status, acknowledgement time, resolution, and whether the
user explicitly resumed, froze, or completed the workflow. Notification rows
record channel, recipient, attempts, delivery state, and timestamps. Notification
failure never closes or releases a handoff.

## Plane B — append-only learning data

Plane B is a shared schema because its purpose is cross-tenant learning. UPDATE
and DELETE grants are revoked. It contains no raw profile data, rendered content,
message text, handoff examples, names, URLs, emails, or free-form replies.

### `events`

| field | purpose |
|---|---|
| `event_id` | UUID primary key |
| `tenant_ref`, `prospect_ref` | non-reversible HMAC references |
| `campaign_ref` | non-PII campaign segmentation |
| `event_type` | allow-listed catalog value |
| `variant_id` | optional structural content variant |
| `payload` | allow-listed, PII-validated structured values |
| `fit_score`, `warmth_score` | score snapshot at event time |
| `occurred_at` | TimescaleDB time dimension |

MVP event catalog:

`suspect_imported` · `prospect_discovered` · `fit_scored` · `fit_qualified` · `fit_disqualified` ·
`warming_started` · `followed` · `post_liked` ·
`comment_drafted` · `comment_approved` · `comment_posted` ·
`comment_received_reply` · `connection_sent` · `connection_accepted` ·
`profile_view_received` · `content_reaction_received` ·
`comment_reply_received` · `warmth_scored` · `warmth_threshold_crossed` ·
`message_generated` · `message_sent` · `followup_sent` · `message_replied` ·
`reply_classified` ·
`handoff_signal_detected` · `handoff_created` · `handoff_acknowledged` ·
`handoff_resolved` · `automation_paused` · `automation_resumed` ·
`opt_out` · `sql_handoff` · `meeting_booked` · `deal_won` · `deal_lost` ·
`account_warning` · `account_restricted`.

### `message_variants`

Stores a PII-free template or generation strategy plus structural features such
as length, question/CTA type, tone, language, interaction-reference flag,
personalization-slot count, model/version, and policy version. It never stores a
rendered message or identifying source text.

## PII Gate

Every Plane B append passes all checks:

1. **Schema allow-list:** unknown keys and free text are rejected by default.
2. **Entity detection:** permitted textual enums/bands are scanned for names,
   email addresses, phone numbers, URLs, and other identifiers.
3. **Banding:** identifying raw numerics become approved ranges where required.
4. **Reference validation:** tenant, prospect, campaign, and variant references
   must be the approved HMAC/UUID forms.

A rejection fails closed, raises an operational alert, and never silently drops
the workflow transition that produced it.

## Consent, retention, and erasure

- Tenant sharing tier: `none`, `anonymized_benchmarks`, or `full_optimization`.
- Plane A retention defaults to 24 months after prospect inactivity and supports
  export and hard deletion.
- Plane B remains only while it is demonstrably non-identifying. Tenant-key
  rotation plus Plane A deletion severs prospect linkage.
- Intelligence collection must record source, capture time, and lawful policy.
- Legal review for GDPR, Loi 09-08, LinkedIn terms, and target markets is a
  launch dependency, not a substitute for the technical controls.
