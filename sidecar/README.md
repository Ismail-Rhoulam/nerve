# Nerve sidecar — PII Gate + Fit/Warmth scoring

One of the two permitted language seams in the Nerve modular monolith
(`CLAUDE.md` architecture laws). A single **localhost-only** FastAPI service that
does two jobs:

1. **PII Gate** — the one-way, fail-closed valve into the PII-free Plane B
   learning store. Three ordered checks: schema allow-list → numeric banding →
   Presidio NER (`.docs/03-data-model.md`).
2. **Fit / Warmth scoring** — a non-LLM weighted rules engine (v0) behind a
   swappable `Scorer` interface, ready to be replaced by a trained sklearn model
   without changing any caller (`.docs/04-scoring.md`).

The service is **stateless** — it never touches Postgres. Elixir owns all DB
writes and calls this service over localhost.

## Layout

```
sidecar/
  app/
    main.py              FastAPI app + lifespan (builds analyzer + scorers once)
    routes.py            the HTTP contract
    gate/
      allow_list.py      ALLOW_LIST (every .docs/03 event_type) + PiiGateReject
      banding.py         band() + employee/revenue/recency/deal/score band tables
      ner.py             build_analyzer(), PII_ENTITIES, SCORE_THRESHOLD, SPACY_MODEL
      alerting.py        alert_pii_blocked() -> structured WARNING log line
      pii_gate.py        pii_gate(): allow-list -> banding -> NER, fail-closed
    scoring/
      base.py            Scorer Protocol (rules -> trained model swap)
      rules.py           RulesFitScorer + RulesWarmthScorer (.docs/04)
      config.py          default per-tenant weights/points/thresholds
  tests/
    test_pii_gate.py     locking cases per event_type family + edge cases
    test_scoring.py      fit thresholds, warmth decay/thresholds, weight override
  requirements.txt
  Dockerfile
  pytest.ini
```

## Run with Docker (the supported path)

The host Python is 3.14 and lacks spaCy/sklearn wheels — always use Docker.

Build (test image, small spaCy model — smaller/faster):

```bash
docker build --build-arg SPACY_MODEL=en_core_web_sm -t nerve-sidecar:test sidecar/
```

Build (production image, large spaCy model):

```bash
docker build -t nerve-sidecar sidecar/
```

The small model `en_core_web_sm` is **always** installed, so tests can run with
`SPACY_MODEL=en_core_web_sm` against either image.

Run the test suite in the image:

```bash
docker run --rm -e SPACY_MODEL=en_core_web_sm nerve-sidecar:test pytest -q
```

Boot the service (localhost-only — publish loopback so the loopback interface is
the only path in, honouring the localhost invariant):

```bash
docker run -d --name nerve-sidecar \
  -e SPACY_MODEL=en_core_web_sm \
  -p 127.0.0.1:8001:8001 \
  nerve-sidecar:test
```

In production, set `SPACY_MODEL=en_core_web_lg` and use the production image.

## HTTP contract

The Elixir side depends on these exact shapes — do not deviate.

### `GET /health`

```
200 {"status": "ok", "scorer": "rules-v0"}
```

### `POST /gate/screen`

Run a candidate Plane B record through the PII Gate.

Request:

```json
{"event_type": "connection_accepted",
 "record": {"event_type": "connection_accepted",
            "employee_count": "11-50",
            "days_since_connection_sent": "2-7d",
            "industry_band": "saas",
            "connection_degree": "2nd"}}
```

Pass:

```
200 {"ok": true, "record": {..normalized..}}
```

Reject (fail-closed — unknown event_type, undeclared field, raw numeric, or PII):

```
422 {"ok": false, "reason": "<why>"}
```

### `POST /score/fit`

Request:

```json
{"features": {"role_match": 1.0, "company_size_in_band": 1.0,
              "industry_match": 1.0, "geo_lang_match": 1.0,
              "seniority": "c_level", "activity_level": 1.0,
              "intent_signals": 1.0, "hard_filter_excluded": false},
 "weights": {"role_match": 30}}
```

`weights` is optional (per-tenant override of declared signal weights;
unknown keys ignored). Response:

```
200 {"fit_score": 0..100,
     "band": "priority" | "standard" | "discard",
     "contributions": {"role_match": 25.0, ...}}
```

Bands: `>=70` priority · `50-69` standard · `<50` discard. `hard_filter_excluded`
forces score 0.

### `POST /score/warmth`

Request:

```json
{"events": [{"event_type": "connection_accepted",
             "occurred_at": "2026-06-19T12:00:00+00:00"}],
 "now": "2026-06-19T12:00:00+00:00",
 "connected": true,
 "pending_days": null}
```

Response:

```
200 {"warmth_score": 0..100,
     "decay_applied": int,
     "eligible": bool,
     "priority": bool}
```

Rules (`.docs/04`): earning-event points summed, then `-10` per **full** 14 days
since the most recent event (floor 0), then a one-time `-15` if `pending_days >
21`. `eligible = warmth >= 40 AND connected`; `priority = warmth >= 60`.

## Hard rules honoured

- **Localhost only.** Publish `127.0.0.1:8001:8001`; never expose off-box.
- **Fail-closed everywhere.** Any gate doubt rejects; default is deny.
- **No PII reaches Plane B.** Free text blocked by default; raw numerics
  rejected; NER on any opened text field.
- **No managed services / no second datastore / no external queue.** The service
  is stateless; only FastAPI + Presidio + sklearn (vendored libs) are used.
- **Scores never short-circuit safety.** Fit buys queue priority; Fit+Warmth
  crossing thresholds only makes a prospect *eligible* — the human approval gate
  and the `.docs/05` caps still govern every action.

## Swapping rules → a trained model later

Both `RulesFitScorer` and `RulesWarmthScorer` satisfy the `Scorer` protocol
(`app/scoring/base.py`). After ~2-3k logged outcomes, train a model, persist it,
and build a `ModelScorer` that satisfies the same protocol — the routes and the
Elixir caller are unchanged.
