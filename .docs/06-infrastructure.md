# 06 — Infrastructure, Operations, and Scaling

**Status:** Product contract for the automated LinkedIn MVP
**Last updated:** 2026-07-10

## MVP deployment

The first production deployment is self-hosted on Hetzner with:

- one Phoenix release;
- one private Python/FastAPI scoring sidecar;
- one bounded Node/Playwright worker pool;
- PostgreSQL with TimescaleDB and Oban;
- Caddy for public TLS and reverse proxy; and
- scheduled backup, health-check, and restore-verification jobs.

Docker Compose is the deployment unit. Only Caddy exposes public ports. Database,
Python, browser-worker control, metrics, and proxy credentials remain on private
networks. Production TLS uses a publicly trusted certificate; `tls internal` is
for local/private environments only.

## Availability and recovery targets

MVP targets:

- daily encrypted logical backup plus continuous WAL archiving;
- backup copies shipped off the application host;
- **RPO ≤1 hour** and **RTO ≤4 hours**;
- monthly automated restore verification; and
- graceful workflow rehydration after deploy or host restart.

Backups that have not passed a restore test are not considered valid. Session
state, proxy credentials, encryption keys, and database backups use separate
access controls; keys are not stored only beside the ciphertext they protect.

## Proxy control plane

Each connected LinkedIn account receives one dedicated stable residential/ISP
proxy. The control plane owns:

- account-to-proxy assignment and history;
- encrypted upstream credentials;
- pre-dispatch health and egress-identity checks;
- quarantine and explicit failover workflow; and
- usage and cost metering per tenant and account.

A proxy may not be silently rotated. A required change pauses automation,
notifies the user, revalidates the LinkedIn session, and resumes only after the
account is healthy.

Workers connect through an internal gateway or typed provider adapter so provider
changes do not alter workflow code. Prospect discovery may use a separate
collection pool later, but it must never contaminate authenticated account
session routing.

## Notification delivery

In-app notifications are persisted in PostgreSQL and delivered in real time by
PubSub/LiveView. Transactional email is delivered through a swappable SMTP or API
adapter. A notification has an idempotency key, delivery attempts, receipt state,
and escalation status.

Handoff creation does not depend on email success: the case and human ownership
commit first, then delivery retries independently.

## Observability

Structured logs, metrics, and alerts must carry tenant-safe references and a
workflow/action correlation ID without raw PII or message bodies.

Required dashboards:

- LinkedIn account health, warnings, challenges, and proxy identity;
- actions reserved/dispatched/succeeded/unknown by account and kind;
- cap usage, queue depth, oldest eligible job, and missed windows;
- scoring latency/failures and threshold crossings;
- inbox synchronization lag;
- handoff creation, notification delivery, acknowledgement, and resolution time;
- PII Gate rejections; and
- backup age, WAL archive health, and last successful restore test.

## Capacity model

Browser RAM and safe dispatch throughput are the binding resources. Begin with a
single host sized for the current active accounts and a small worker pool. Select
the exact Hetzner plan and proxy vendor from current quotes at deployment time;
prices and product names are deliberately not architecture constants.

Scale in this order:

1. tune and bound the local browser pool using measured queue/utilization data;
2. move Playwright workers to a private dedicated worker host when browser RAM or
   concurrency threatens Phoenix/PostgreSQL stability;
3. move PostgreSQL to a dedicated host when database latency, recovery, or I/O
   requires it; and
4. introduce additional application/database cells only at measured tenant or
   workload limits.

The Phoenix application remains the business-control plane even when workers
move to separate hosts.

## Tenant routing and database isolation

Plane A uses forced RLS from day one. Keep a tenant routing abstraction so a
tenant can later move to another database cell without changing domain code.
For MVP all routes may resolve to one PostgreSQL instance, but application code
must not assume that forever.

Requirements:

- tenant context is set transactionally before every Plane A query;
- no application role has `BYPASSRLS`;
- cross-tenant learning queries use Plane B only;
- routing changes are audited and cache invalidation is bounded; and
- migrations are compatible with future cell-by-cell rollout.

Do not build multiple cells, regional browser placement, predictive browser
prewarming, Kubernetes, ClickHouse, or enterprise physical isolation until a
measured trigger and paying demand justify them.

## Deployment and secret handling

- Build immutable images and pin dependencies.
- Run compilation, formatting, static analysis, unit/integration tests, migration
  checks, RLS checks, PII Gate tests, and browser contract tests in CI.
- Run database migrations as an explicit release step before traffic switches.
- Keep LLM, SMTP, proxy, encryption, and database credentials in a production
  secret mechanism, never `.env` committed to Git.
- Support graceful shutdown: stop new reservations, finish or safely mark active
  browser outcomes, and persist workflow state.
- Roll back application images only when the database migration contract permits;
  use forward fixes for irreversible migrations.
