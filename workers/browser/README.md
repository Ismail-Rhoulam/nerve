# Nerve — Browser Worker (Node/Playwright seam)

The second of Nerve's two permitted language seams (`.docs/02-architecture.md`): a
**thin, resident Node process** that operates LinkedIn per user. It executes **one
atomic browser action per request** and reports events. It makes **no decisions** —
all orchestration (caps, business-hours window, cadence, retries, scoring, the
human approval gate) lives in Elixir. The worker is dumb on purpose.

> Hard law: binds **`127.0.0.1` only** (localhost/internal — never `0.0.0.0`). The
> only browser egress is each user's **dedicated residential proxy**, passed per job.

## The model (per `.docs/02` + `.docs/05`)

Resident Node + Playwright module warm, **no warm browser**. Each `/execute` runs
the full cycle in a slot, then tears the browser down:

```
restore (storageState + pinned proxy + geo-consistent locale/timezone)
  -> health-check
       -> healthy:   act -> save refreshed session
       -> unhealthy: re-auth path (mutate NOTHING, no action taken)
  -> close context + browser   (ALWAYS, in finally — a leaked Chromium is a RAM leak)
```

A **fixed-size slot pool** (`WORKER_SLOTS`, default 4) is the concurrency limit and
therefore the **RAM ceiling** — N is sized to the peak hour of the demand curve, not
the user count. The two operational numbers from `.docs/05` (**queue depth**,
**slot utilization**) are exposed at `/metrics`.

## HTTP contract (Elixir `BrowserOps` calls these)

All endpoints on `http://127.0.0.1:8002`.

### `GET /health`
```json
200 {"status":"ok","slots":4}
```

### `GET /metrics`
```json
200 {"queue_depth":0,"slot_utilization":0.0,"slots_total":4,"slots_busy":0}
```

### `POST /execute`
One call performs exactly **one** atomic action, then frees the slot.

Request body:
```json
{
  "action": "profile_view" | "follow" | "like" | "comment" | "connection_request" | "message",
  "user_id": "string",
  "params": {
    "profile_url": "https://www.linkedin.com/in/...",   // profile_view, follow, connection_request, message
    "post_url":    "https://www.linkedin.com/feed/...",  // like, comment
    "comment_body":"approved text",                       // comment (human-approved upstream)
    "message_body":"approved text",                       // message (human-approved upstream)
    "note":        "approved note",                       // connection_request (optional)
    "delay_ms":    0,                                      // Elixir-decided base delay (jittered here)
    "locale":      "en-US",                                // must match the proxy geography
    "timezone_id": "Europe/Berlin"                         // must match the proxy geography
  },
  "proxy_url": "http://user:pass@gateway.example.com:8000", // pins this user's residential IP
  "dry_run": false                                          // true = everything except the final mutating click
}
```

Responses:
```json
// success (action ran, or simulated under dry_run)
200 {"ok": true,  "session_health": "ok",
     "result": { ... }, "events": [ { "event_type": "...", "payload": { ... } } ] }

// re-auth required — session expired/challenged, NO action taken, NOTHING mutated
200 {"ok": false, "session_health": "expired" | "challenged", "reauth_required": true}

// schema-invalid request body
422 {"error": "invalid_request", "details": { ... }}

// action failed (session was healthy, the action itself failed → Elixir Oban retry)
502 {"ok": false, "session_health": "ok", "failed": true, "error": "...",
     "events": [ { "event_type": "action_failed", "payload": { ... } } ] }
```

`session_health` lets Elixir distinguish a plain expiry from a checkpoint/challenge
(captcha/2FA wall) and route accordingly. The `dry_run` flag does everything except
the single mutating click — for the 14-day Wizard-of-Oz pilot (`.docs/07`).

## Configuration (env)

| Var            | Default                     | Meaning                                              |
| -------------- | --------------------------- | ---------------------------------------------------- |
| `WORKER_SLOTS` | `4`                         | Slot pool size = concurrency = RAM ceiling (N).      |
| `WORKER_HOST`  | `127.0.0.1`                 | Bind host. **Do not** change to `0.0.0.0`.           |
| `WORKER_PORT`  | `8002`                      | Bind port.                                           |
| `SESSIONS_DIR` | `/var/lib/nerve/sessions`   | Per-user `storageState` JSON (`<user_id>.json`).     |
| `LOG_LEVEL`    | `info`                      | pino log level. `proxy_url` is redacted in logs.     |

## Run

### Locally (Node 22–24; host Node 26 may be too new for some deps)
```bash
cd workers/browser
npm install
npx playwright install chrome   # only needed to drive a real browser
npm run build && npm start      # serves on 127.0.0.1:8002
npm test                        # vitest — Playwright is MOCKED, no real LinkedIn
```

### Docker (recommended — pinned Playwright base, matching browser binaries)
```bash
docker build -t nerve-browser:test workers/browser/

# The worker binds 127.0.0.1 INSIDE its namespace (the two-seams law), so a
# published `-p` port cannot reach it. Co-locate it with Elixir on the host's
# loopback via host networking (Linux), which is how the seam is meant to run:
docker run --rm --network host \
  -e WORKER_SLOTS=4 \
  -v nerve-sessions:/var/lib/nerve/sessions \
  nerve-browser:test
# -> Elixir BrowserOps reaches it at http://127.0.0.1:8002 on the same host.
```

> Do **not** expose it via `-p 0.0.0.0:8002:8002` — that would defeat the
> localhost-only invariant. The worker is an internal seam, never internet-facing.

## Layout

```
src/
  server.ts              Fastify server (127.0.0.1:8002); /health /metrics /execute
  pool.ts                N-slot concurrency limiter; queueDepth + slotUtilization
  runAction.ts           restore -> healthCheck -> (act | re-auth) -> save -> close
  session.ts             storageState load/save; health-check; real Playwright launcher
  proxy.ts               per-user proxy resolution (never shared across users)
  types.ts               zod schemas for the request/response contract
  actions/
    selectors.ts         the brittle LinkedIn selector surface, in ONE place
    common.ts            shared action helpers (jitter, navigate, requireParam)
    profileView.ts follow.ts like.ts comment.ts connectionRequest.ts message.ts
    index.ts             exhaustive action dispatch (TS `never` catches a missed case)
test/
  mockPlaywright.ts      in-memory fake of the Playwright surface (no real browser)
  pool.test.ts session.test.ts runAction.test.ts server.test.ts
```

## What is NOT built here (deliberately — `.docs/02`)

No warm-sleep browser caches, no predictive pre-spawning, no cross-region worker
placement — those are scale-stage optimizations. No scoring, no cap/window/cadence
logic, no external queue, no second datastore. Elixir + Oban own all of that.
