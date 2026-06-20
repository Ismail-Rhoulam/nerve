-- Nerve Postgres bootstrap — runs ONCE on first cluster init (as the container
-- superuser, against POSTGRES_DB). It establishes the two-role split that makes
-- "the app can never bypass RLS" a structural fact (.docs/03):
--
--   * nerve_owner — owns the schema, runs migrations (DDL). NOSUPERUSER,
--                   NOBYPASSRLS: even the owner is subject to FORCEd policies.
--   * nerve_app   — the runtime role. NOSUPERUSER, NOBYPASSRLS, no DDL.
--                   Gets DML on owner-created tables via default privileges,
--                   minus UPDATE/DELETE on the append-only events table.
--
-- Passwords here are bootstrap defaults for the self-hosted box; override via the
-- compose env / secrets. Roles are cluster-global; the TimescaleDB extension is
-- per-database and created below for POSTGRES_DB.

\set ON_ERROR_STOP on

-- TimescaleDB extension requires superuser; create it here, never in a migration.
CREATE EXTENSION IF NOT EXISTS timescaledb;

-- pgcrypto gives gen_random_uuid() on older PGs; harmless on PG16 (built-in).
CREATE EXTENSION IF NOT EXISTS pgcrypto;

DO $$
BEGIN
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'nerve_owner') THEN
    CREATE ROLE nerve_owner LOGIN PASSWORD 'nerve_owner_pw'
      NOSUPERUSER NOBYPASSRLS NOCREATEDB NOCREATEROLE;
  END IF;

  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'nerve_app') THEN
    CREATE ROLE nerve_app LOGIN PASSWORD 'nerve_app_pw'
      NOSUPERUSER NOBYPASSRLS NOCREATEDB NOCREATEROLE;
  END IF;
END
$$;

-- Owner owns the database and the public schema so it can run migrations. This
-- script runs connected to POSTGRES_DB; derive the name dynamically (the docker
-- entrypoint does not expose it as a psql `:variable`).
DO $$ BEGIN EXECUTE format('ALTER DATABASE %I OWNER TO nerve_owner', current_database()); END $$;
ALTER SCHEMA public OWNER TO nerve_owner;

-- App role: connect + use schema, but no object creation.
DO $$ BEGIN EXECUTE format('GRANT CONNECT ON DATABASE %I TO nerve_app', current_database()); END $$;
GRANT USAGE ON SCHEMA public TO nerve_app;

-- Future tables/sequences created by nerve_owner are usable (DML) by nerve_app.
-- Append-only Plane B (events) REVOKEs UPDATE/DELETE for nerve_app in its migration.
ALTER DEFAULT PRIVILEGES FOR ROLE nerve_owner IN SCHEMA public
  GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO nerve_app;
ALTER DEFAULT PRIVILEGES FOR ROLE nerve_owner IN SCHEMA public
  GRANT USAGE, SELECT ON SEQUENCES TO nerve_app;
