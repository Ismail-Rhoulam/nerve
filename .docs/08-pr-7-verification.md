# PR 7 Strict Review Verification

**Scope:** automated LinkedIn MVP contract realignment
**Target:** `fix/mvp-contract-realignment` into `dev`
**Verification date:** 2026-07-22

## Architecture and safety changes

- Proxy control now requires an explicit provider URL template and route secret.
  Each LinkedIn account gets a deterministic, independently revocable route key.
  Production has no container-local proxy fallback and fails startup when provider,
  sourcing proxy, or email delivery configuration is missing.
- Inbound messages are durable state machines. Retries resume stored-but-incomplete
  work through halt, event, scoring, suppression/handoff effects, and completion.
- Comment and message drafts retain evidence IDs, source URLs, claim metadata,
  freshness, content hashes, and target ownership. Policy validation runs before
  persistence, approval, reservation, and final mutation authorization.
- Quota release is period-aware. Old daily/weekly reservations cannot decrement a
  new period, and concurrent reconciliation settles each reservation once.
- A durable succeeded action attempt is authoritative. Draft dispatch, workflow
  advancement, follow-up event, and one replacement job reconcile transactionally.
- Follow-up delay is randomized inside the mandatory 3-5 day window and persisted.
  A tenant can tighten the lower bound but cannot configure a one-day follow-up.
- Messaging requires `prospect.connected` before reservation and again at final
  authorization, with connection and workflow version fencing.
- Browser completion evidence is scoped to the authenticated actor and intended
  post/thread. It must identify a newly created entity with a stable external ref.
- Handoffs support structured intent/category rules, immutable versions,
  deactivate/reactivate, authorized assignment/reassignment, assignment history,
  full thread/intelligence context, age/escalation, and delivery state.
- Mandatory notification channels persist atomically. Exhausted email delivery
  creates an independent durable in-app escalation and emits telemetry.
- Composite tenant foreign keys reject cross-tenant suppression, attempt, message,
  case, and assignment-history references even when changesets are bypassed.

## Migrations and upgrade behavior

### `20260717000002_add_proxy_control_history.exs`

Existing encrypted `linkedin_accounts.proxy_url` values are copied into a
`legacy_import` assignment before the source field is cleared. Affected accounts
are paused, health is reset, their connection version is incremented, and a
quarantine history row is recorded. No legacy credential is silently discarded.

### `20260722000001_harden_strict_review_invariants.exs`

Adds inbound processing checkpoints, structured draft provenance, stable follow-up
state, local reconciliation state, tenant-composite constraints, assignment history,
and operator migration notifications. Assignments without account-specific route
keys are quarantined and their accounts are fenced.

This migration is intentionally forward-only because removing tenant constraints or
unquarantining unverifiable routes would weaken safety. Roll back the application
image only to a revision compatible with these columns; otherwise deploy a forward
fix.

### `20260722000002_bind_comment_target_ownership.exs`

Adds encrypted target-owner provenance to drafts. It is additive. Older rows without
this evidence fail closed for comment dispatch and must be regenerated.

The populated-upgrade regression test starts with an active account containing an
encrypted legacy proxy and proves credential preservation, account pause, version
fencing, history, source clearing, and operator notification.

## Automated verification

Run from the repository root unless a working directory is stated.

```powershell
$env:MIX_ENV = "test"
$env:NERVE_DB_ROLE = "owner"
mix ecto.migrate
Remove-Item Env:NERVE_DB_ROLE

mix format --check-formatted
mix compile --warnings-as-errors
mix credo --strict
mix test
mix hex.audit

python priv/ci/guard_runner.py forbidden-dependency-guard.py 'mix.exs' 'mix.lock' '**/package.json' '**/package-lock.json' '**/requirements.txt' '**/pyproject.toml' 'docker-compose*.yml' 'compose*.yml'
python priv/ci/guard_runner.py rls-migration-guard.py 'priv/repo/migrations/*.exs'

cd workers/browser
npm audit --audit-level=moderate
npm test
npm run typecheck
npm run build
cd ../..

docker build -t nerve-sidecar:strict-review sidecar
docker run --rm nerve-sidecar:strict-review pytest -q
```

Results on 2026-07-22:

- ExUnit: 132 passed.
- Browser worker: 82 passed; typecheck and build passed.
- Python sidecar: full pytest suite passed.
- Node audit: 0 vulnerabilities (`fast-uri` resolved to 3.1.4).
- Hex audit: no retired or advisory packages.
- Architecture dependency and forced-RLS guards passed.
- `git diff --check` passed.

## Real two-account proxy verification

This check runs inside the deployed application container and performs two real
session validations per account. It fails unless both accounts stay healthy, each
account keeps the same egress/fingerprint/version, and the two accounts use distinct
egress IPs. Output contains hashes only; no raw IP, proxy URL, cookie, or profile URL.

```powershell
docker compose exec -T app /app/bin/nerve rpc 'Nerve.Release.verify_linkedin_pilot("pilot", "ACCOUNT_UUID_1,ACCOUNT_UUID_2", 2)'
```

Expected output begins with:

```json
{"status":"passed","evidence":{"rounds":2,"accounts":[...]}}
```

## Integrated acceptance run

The real acceptance run still requires two dedicated proxy subscriptions, two test
LinkedIn accounts with valid Playwright storage state, and controlled test prospects.
Record timestamps and hashed attempt/account refs for each step:

1. Run the two-account verifier above twice, separated by a container restart.
2. Dispatch a comment to a controlled post and confirm the evidence ref identifies a
   newly created comment owned by the authenticated actor on the intended post.
3. Dispatch a message in a controlled thread and confirm a newly created outbound
   message owned by the actor; an identical older message must not satisfy the check.
4. Pause the campaign after reservation but before final mutation; confirm no external
   action and a released reservation.
5. Restart after worker-reported external success; confirm the existing successful
   attempt repairs local state and creates exactly one next job without a duplicate.
6. Send a real opt-out reply; confirm durable suppression precedes classification and
   no later action is authorized.
7. Send a configured meeting-intent reply; confirm human ownership, one handoff case,
   persistent in-app delivery, retryable email, and no post-handoff automation.

Unit, database, and worker contract tests cover these failure sequences, but they are
not a substitute for the real-account evidence required by `.docs/07-pilot.md`.
