# Deploying Nerve (Hetzner, self-hosted)

One Hetzner box runs the whole stack via Docker Compose; **only Caddy publishes
ports** (`.docs/06`). The two localhost seams (ML sidecar, browser workers) and
Postgres are never exposed.

## Topology
```
Caddy (:80/:443, TLS)  ──►  app (Phoenix release, Bandit on 127.0.0.1)
                                 │  localhost / internal network
                  ┌──────────────┼─────────────────┐
            sidecar:8001     browser:8002      db:5432 (Postgres + TimescaleDB)
          (PII Gate +        (Playwright        Plane A (RLS) · Plane B (events)
           Fit/Warmth)        worker pool)
                                 │
                External: LLM API · residential proxy IPs
```

## First deploy
1. Provision a **Hetzner CX33** (~$9/mo, 4 vCPU / 8 GB). Point a DNS A record at it.
2. `cp .env.example .env` and fill every value. Generate secrets:
   - `SECRET_KEY_BASE`: `mix phx.gen.secret` (or `openssl rand -base64 64`).
   - `NERVE_CLOAK_KEY`: `openssl rand -base64 32` (Plane A PII encryption).
   - `NERVE_GLOBAL_TENANT_KEY`: `openssl rand -base64 48` (Plane B tenant_ref HMAC).
   - DB passwords for `nerve_owner` / `nerve_app`.
3. `docker compose -f docker-compose.yml up -d --build`
   - Postgres first-boot runs `priv/postgres/init/00-init.sql`: creates the two
     roles (`nerve_owner` owns the schema; `nerve_app` is `NOSUPERUSER NOBYPASSRLS`),
     installs TimescaleDB, sets least-privilege defaults.
   - The `app` entrypoint runs migrations **as `nerve_owner`**, then boots the app
     **as `nerve_app`** — so the running system can never bypass RLS (`.docs/03`).
4. Seed the pilot workspace + operator (against the running node so the Cloak
   Vault is up): `docker compose exec app /app/bin/nerve rpc "Nerve.Release.seed()"`
5. Provision one residential proxy IP per active user through the proxy control
   plane (`Nerve.BrowserOps.ProxyControl.provision/3`), reactively at onboarding.

## The two-role split (why migrations and the app use different DB users)
- `nerve_owner` — owns tables, runs DDL. Migrations only. Subject to FORCE RLS.
- `nerve_app` — runtime DML, no DDL, **never** `BYPASSRLS`. Forced RLS applies.
- Resolved in `config/runtime.exs` via `NERVE_DB_ROLE` (the entrypoint sets
  `owner` for the migrate step only).

## Backups / PITR (from week one)
- `priv/ops/backup.sh` takes a logical dump **and** a base backup to `BACKUP_DIR`.
  Run it from cron and **ship `BACKUP_DIR` off-box** (another provider/region).
- For true point-in-time recovery, enable WAL archiving on Postgres
  (`archive_mode=on`, `archive_command` copying WAL into `BACKUP_DIR/wal`) and pair
  it with the base backup. Granular per-tenant restore is a later build.
- **Verify restores**: periodically restore the latest dump into a throwaway
  Postgres and run the RLS invariant tests against it.

## Operate it like a shift manager (.docs/05/06)
Watch the two numbers on the dashboard / LiveDashboard:
- **queue depth** (`nerve.browser_pool.queue_depth`) — actions waiting for a slot.
- **slot utilization** (`nerve.browser_pool.slot_utilization`).

Scale-out trigger: when a single box can't hold peak concurrent browsers during a
region's business hours, **move the browser workers to their own box** (a Hetzner
AX-line dedicated server) — keep Phoenix + Postgres on the main box. The monolith
stays one logical deployable; only the RAM-hungry Node workers move. Do not scale
the cloud box up indefinitely.

## Hard rules that gate a merge
CI (`.github/workflows/ci.yml`) fails the build on any of:
- a Plane A table (carrying `tenant_id`) without **forced** RLS;
- a cross-context boundary breach (`mix compile --warnings-as-errors`);
- a forbidden managed dependency / second datastore / external queue;
- a hardcoded DSN in `lib/`.
A human approves every merge to production.
