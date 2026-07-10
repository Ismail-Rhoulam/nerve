# 01 — Technology Stack

**Status:** Product contract for the automated LinkedIn MVP
**Last updated:** 2026-07-10

Nerve is a multi-tenant SaaS that automates LinkedIn lead generation, warming,
personalized outbound, and qualified-conversation handoff. Every technology
choice below serves that lifecycle.

## Backend and orchestration — Elixir + Phoenix

Nerve runs large numbers of long-lived workflows: one per active prospect,
plus coordination for LinkedIn sessions, per-account safety limits, inbox
monitoring, and human handoffs. The BEAM provides cheap supervised processes,
fault isolation, scheduling, and message passing without a separate workflow
platform.

- Phoenix contexts enforce domain boundaries in a modular monolith.
- OTP processes coordinate prospect workflows and account-level safety state.
- Phoenix PubSub delivers real-time handoffs, warnings, and workflow updates.
- Phoenix LiveView provides the SaaS control panel without a separate SPA.

## Product interface — Phoenix LiveView + Tailwind

The MVP interface includes:

- onboarding and LinkedIn account connection;
- an editable Ideal Customer Profile (ICP) panel;
- campaign activation, pause, and safety controls;
- lead pipeline, Fit and Warmth explanations, and conversation history;
- a handoff-signal panel where users define the replies that require them;
- a real-time handoff inbox with notifications and ownership controls; and
- account-health, action-budget, and outcome reporting.

Small JavaScript hooks are permitted where browser APIs require them. A
separate frontend application or public API layer is not required for MVP.

## Durable work — Oban on PostgreSQL

Oban owns retryable and scheduled work: discovery runs, intelligence refreshes,
browser-action dispatch, inbox synchronization, score recomputation, follow-ups,
notification delivery, and safety-window resets. Jobs survive restarts and use
idempotency keys so a retry cannot repeat a LinkedIn action or message.

OTP owns live coordination; PostgreSQL and Oban own durable intent. A workflow
must be reconstructable after a deploy or crash.

## Database — PostgreSQL + TimescaleDB

One database engine serves:

- tenant, user, LinkedIn-session, prospect, campaign, conversation, and handoff
  data in the RLS-protected Identity Plane;
- the append-only, PII-free learning event log in TimescaleDB; and
- model features, score snapshots, action reservations, and job state.

No Redis or separate vector database is required for MVP. Prospect intelligence
used for personalization remains in the Identity Plane.

## Scoring — Python/FastAPI sidecar

Fit and Warmth are distinct non-LLM scoring systems served through one
localhost-only Python interface.

- **Fit Score** evaluates a prospect against the tenant's editable ICP.
- **Warmth Score** evaluates reciprocal engagement and relationship readiness.

MVP starts with explainable tenant-configured rules. The same interface can
serve trained tabular models after enough outcome data exists. Model training
must never delay the MVP.

## LinkedIn automation — Node/TypeScript + Playwright

Playwright workers operate the user's authenticated LinkedIn account through a
dedicated proxy. A worker performs one atomic operation and reports the result;
it never chooses the next action. Supported MVP operations are:

- prospect discovery and permitted profile/activity collection;
- follow, like/react, comment, and connection request;
- personalized message and follow-up dispatch;
- inbox synchronization and reciprocal-signal capture; and
- session health, challenge, warning, and restriction detection.

All sequencing, eligibility, safety, and handoff decisions remain in Elixir.

## Language intelligence — hosted LLM behind an Elixir client

The LLM is not the Fit or Warmth model. It has three bounded tasks:

1. **Comment generation:** uses the target post plus campaign voice and policy.
2. **Message personalization:** uses the full permitted prospect dossier,
   including profile, company, activity, posts, job signals, observed interests,
   engagement history, and the tenant's offer.
3. **Reply and handoff classification:** evaluates an inbound message against
   the tenant's configured handoff signals and returns structured evidence and
   confidence.

Outputs are schema-validated. A generated action can dispatch only after the
workflow, safety, policy, and idempotency gates pass. When a handoff signal
matches, automation loses ownership of the thread before any notification is
sent.

## Hosting — Docker Compose, Caddy, Hetzner

The MVP deploys as one Phoenix release, one Python sidecar, a bounded Playwright
worker pool, and PostgreSQL/TimescaleDB under Docker Compose. Caddy terminates
public TLS. Internal services bind to the private Compose network or localhost
and are never exposed publicly.

## Required external inputs

1. **Hosted LLM API** for high-quality personalization and reply classification.
2. **Dedicated static residential/ISP proxies** for stable per-account egress.
3. **Transactional email/SMTP delivery** for handoff and account-health alerts;
   in-app real-time notifications are still authoritative.

These are provider-backed inputs behind swappable adapters. Nerve owns the
workflow, scoring, policy, proxy assignment, and notification state.
