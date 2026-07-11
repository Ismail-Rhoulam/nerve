"""Tests for the v0 rules scorers and the HTTP scoring contract (``.docs/04``).

Fit: the >=70 priority / 50-69 standard / <50 discard bands, the hard geo filter,
the seniority point table, and the per-tenant weight override.

Warmth: the earning-event point table, the -10-per-14-day decay (floor 0), the
pending-over-21-days penalty, and the >=40 eligible (with connection) / >=60
priority thresholds.

The HTTP layer is exercised through ``TestClient`` inside a ``with`` block so the
lifespan runs and ``app.state`` is populated.
"""

from __future__ import annotations

from datetime import datetime, timedelta, timezone

from fastapi.testclient import TestClient

from app.main import app
from app.scoring.rules import RulesFitScorer, RulesWarmthScorer


# --- Fit: pure scorer --------------------------------------------------------
def _full_fit_features() -> dict:
    """All signals maxed + c_level seniority -> the 100-point ceiling."""
    return {
        "role_match": 1.0,
        "company_size_in_band": 1.0,
        "industry_match": 1.0,
        "geo_lang_match": 1.0,
        "seniority": "c_level",
        "activity_level": 1.0,
        "intent_signals": 1.0,
    }


def test_fit_perfect_is_priority() -> None:
    result = RulesFitScorer().score({"features": _full_fit_features()})
    assert result.fit_score == 100
    assert result.band == "priority"
    # Contributions sum to the score and cover every weighted signal.
    assert round(sum(result.contributions.values())) == 100
    assert set(result.contributions) >= {
        "role_match",
        "company_size_in_band",
        "industry_match",
        "geo_lang_match",
        "seniority",
        "activity_level",
        "intent_signals",
    }


def test_fit_priority_threshold_boundary() -> None:
    """role(25)+size(15)+industry(15)+seniority c_level(15) = 70 -> priority."""
    f = {
        "role_match": 1.0,
        "company_size_in_band": 1.0,
        "industry_match": 1.0,
        "geo_lang_match": 0.0,
        "seniority": "c_level",
        "activity_level": 0.0,
        "intent_signals": 0.0,
    }
    result = RulesFitScorer().score({"features": f})
    assert result.fit_score == 70
    assert result.band == "priority"


def test_fit_standard_band() -> None:
    """role(25)+industry(15)+manager(8) = 48 -> below 50? add size(15) = 63 standard."""
    f = {
        "role_match": 1.0,
        "company_size_in_band": 1.0,
        "industry_match": 1.0,
        "geo_lang_match": 0.0,
        "seniority": "manager",
        "activity_level": 0.0,
        "intent_signals": 0.0,
    }
    result = RulesFitScorer().score({"features": f})
    assert result.fit_score == 63
    assert 50 <= result.fit_score <= 69
    assert result.band == "standard"


def test_fit_discard_band() -> None:
    """role(25)+ic(3) = 28 -> discard."""
    f = {
        "role_match": 1.0,
        "company_size_in_band": 0.0,
        "industry_match": 0.0,
        "geo_lang_match": 0.0,
        "seniority": "ic",
        "activity_level": 0.0,
        "intent_signals": 0.0,
    }
    result = RulesFitScorer().score({"features": f})
    assert result.fit_score == 28
    assert result.band == "discard"


def test_fit_hard_filter_zeroes_score() -> None:
    """hard_filter_excluded -> 0 regardless of an otherwise-perfect profile."""
    f = _full_fit_features()
    f["hard_filter_excluded"] = True
    result = RulesFitScorer().score({"features": f})
    assert result.fit_score == 0
    assert result.band == "discard"
    assert all(v == 0.0 for v in result.contributions.values())


def test_fit_seniority_points_table() -> None:
    """Seniority contributes its point value, capped by the 15-pt weight."""
    base = {
        "role_match": 0.0,
        "company_size_in_band": 0.0,
        "industry_match": 0.0,
        "geo_lang_match": 0.0,
        "activity_level": 0.0,
        "intent_signals": 0.0,
    }
    assert (
        RulesFitScorer().score({"features": {**base, "seniority": "c_level"}}).fit_score
        == 15
    )
    assert (
        RulesFitScorer().score({"features": {**base, "seniority": "manager"}}).fit_score
        == 8
    )
    assert (
        RulesFitScorer().score({"features": {**base, "seniority": "ic"}}).fit_score == 3
    )


# --- Fit: per-tenant weight override -----------------------------------------
def test_fit_per_tenant_weight_override() -> None:
    """Re-weighting role_match to 50 changes the score for the same features."""
    from app.scoring.config import FitConfig

    f = {
        "role_match": 1.0,
        "company_size_in_band": 0.0,
        "industry_match": 0.0,
        "geo_lang_match": 0.0,
        "seniority": "ic",
        "activity_level": 0.0,
        "intent_signals": 0.0,
    }
    default = RulesFitScorer().score({"features": f}).fit_score  # 25 + 3 = 28
    assert default == 28

    overridden_cfg = FitConfig().with_weight_overrides({"role_match": 50})
    overridden = RulesFitScorer(config=overridden_cfg).score({"features": f}).fit_score
    assert overridden == 53  # 50 + 3


def test_fit_override_ignores_unknown_signal() -> None:
    """A tenant cannot invent a new signal; unknown override keys are ignored."""
    from app.scoring.config import FitConfig

    cfg = FitConfig().with_weight_overrides({"made_up_signal": 99})
    assert "made_up_signal" not in cfg.weights


def test_fit_per_tenant_threshold_override() -> None:
    """The same score is banded against the request's ICP threshold."""
    with TestClient(app) as client:
        response = client.post(
            "/score/fit",
            json={
                "features": _full_fit_features(),
                "thresholds": {"qualification": 100, "standard": 50},
            },
        )
    assert response.status_code == 200
    assert response.json()["fit_score"] == 100
    assert response.json()["band"] == "priority"

    features = _full_fit_features()
    features["intent_signals"] = 0.0
    with TestClient(app) as client:
        response = client.post(
            "/score/fit",
            json={
                "features": features,
                "thresholds": {"qualification": 100, "standard": 50},
            },
        )
    assert response.status_code == 200
    assert response.json()["fit_score"] == 90
    assert response.json()["band"] == "standard"


def test_fit_request_exclusions_force_disqualification() -> None:
    """Tenant hard exclusions are evaluated against the submitted features."""
    features = _full_fit_features()
    features["industry_code"] = "gambling"
    with TestClient(app) as client:
        response = client.post(
            "/score/fit",
            json={
                "features": features,
                "exclusions": {"industry_code": ["gambling", "tobacco"]},
            },
        )
    assert response.status_code == 200
    assert response.json()["fit_score"] == 0
    assert response.json()["band"] == "discard"


# --- Warmth: pure scorer -----------------------------------------------------
def _iso(dt: datetime) -> str:
    return dt.astimezone(timezone.utc).isoformat()


def test_warmth_points_sum_no_decay() -> None:
    """accepted(25)+commented(20)+viewed(15) = 60, no idle time -> no decay."""
    now = datetime(2026, 6, 19, 12, 0, tzinfo=timezone.utc)
    events = [
        {"event_type": "connection_accepted", "occurred_at": _iso(now)},
        {"event_type": "comment_posted", "occurred_at": _iso(now)},
        {"event_type": "profile_view_received", "occurred_at": _iso(now)},
    ]
    result = RulesWarmthScorer().score(
        {"events": events, "now": _iso(now), "connected": True, "pending_days": None}
    )
    assert result.warmth_score == 60
    assert result.decay_applied == 0
    assert result.eligible is True
    assert result.priority is True  # >= 60


def test_warmth_decay_minus_10_per_14_days() -> None:
    """A single +25 event 30 days stale: 2 full 14d periods -> -20 -> 5."""
    now = datetime(2026, 6, 19, 12, 0, tzinfo=timezone.utc)
    last = now - timedelta(days=30)
    events = [{"event_type": "connection_accepted", "occurred_at": _iso(last)}]
    result = RulesWarmthScorer().score(
        {"events": events, "now": _iso(now), "connected": True, "pending_days": None}
    )
    assert result.decay_applied == 20
    assert result.warmth_score == 5
    assert result.eligible is False  # 5 < 40
    assert result.priority is False


def test_warmth_decay_floors_at_zero() -> None:
    """Old low-value event decays below zero -> floored at 0."""
    now = datetime(2026, 6, 19, 12, 0, tzinfo=timezone.utc)
    last = now - timedelta(days=70)  # 5 periods -> -50
    events = [{"event_type": "post_liked", "occurred_at": _iso(last)}]  # +10
    result = RulesWarmthScorer().score(
        {"events": events, "now": _iso(now), "connected": True, "pending_days": None}
    )
    assert result.warmth_score == 0
    assert result.decay_applied == 50


def test_warmth_eligible_requires_connection() -> None:
    """Score >= 40 but not connected -> not eligible."""
    now = datetime(2026, 6, 19, 12, 0, tzinfo=timezone.utc)
    events = [
        {"event_type": "comment_posted", "occurred_at": _iso(now)},  # 20
        {"event_type": "profile_view_received", "occurred_at": _iso(now)},  # 15
        {"event_type": "post_liked", "occurred_at": _iso(now)},  # 10
    ]  # = 45
    connected = RulesWarmthScorer().score(
        {"events": events, "now": _iso(now), "connected": True, "pending_days": None}
    )
    not_connected = RulesWarmthScorer().score(
        {"events": events, "now": _iso(now), "connected": False, "pending_days": None}
    )
    assert connected.warmth_score == 45 and connected.eligible is True
    assert not_connected.warmth_score == 45 and not_connected.eligible is False
    assert connected.priority is False  # 45 < 60


def test_warmth_pending_penalty_over_21_days() -> None:
    """A connection pending > 21 days applies a one-time -15."""
    now = datetime(2026, 6, 19, 12, 0, tzinfo=timezone.utc)
    events = [{"event_type": "connection_accepted", "occurred_at": _iso(now)}]  # 25
    result = RulesWarmthScorer().score(
        {"events": events, "now": _iso(now), "connected": False, "pending_days": 30}
    )
    assert result.warmth_score == 10  # 25 - 15


def test_warmth_pending_penalty_not_applied_under_threshold() -> None:
    now = datetime(2026, 6, 19, 12, 0, tzinfo=timezone.utc)
    events = [{"event_type": "connection_accepted", "occurred_at": _iso(now)}]
    result = RulesWarmthScorer().score(
        {"events": events, "now": _iso(now), "connected": False, "pending_days": 21}
    )
    assert result.warmth_score == 25  # 21 is not > 21


def test_warmth_no_events_is_zero() -> None:
    now = datetime(2026, 6, 19, 12, 0, tzinfo=timezone.utc)
    result = RulesWarmthScorer().score(
        {"events": [], "now": _iso(now), "connected": True, "pending_days": None}
    )
    assert result.warmth_score == 0
    assert result.decay_applied == 0
    assert result.eligible is False


# --- HTTP contract -----------------------------------------------------------
def test_health_endpoint() -> None:
    with TestClient(app) as client:
        r = client.get("/health")
    assert r.status_code == 200
    assert r.json() == {"status": "ok", "scorer": "rules-v0"}


def test_http_score_fit_priority() -> None:
    with TestClient(app) as client:
        r = client.post("/score/fit", json={"features": _full_fit_features()})
    assert r.status_code == 200
    body = r.json()
    assert body["fit_score"] == 100
    assert body["band"] == "priority"
    assert isinstance(body["contributions"], dict)


def test_http_score_fit_weight_override() -> None:
    f = {
        "role_match": 1.0,
        "company_size_in_band": 0.0,
        "industry_match": 0.0,
        "geo_lang_match": 0.0,
        "seniority": "ic",
        "activity_level": 0.0,
        "intent_signals": 0.0,
    }
    with TestClient(app) as client:
        r = client.post(
            "/score/fit", json={"features": f, "weights": {"role_match": 50}}
        )
    assert r.status_code == 200
    assert r.json()["fit_score"] == 53


def test_http_score_warmth() -> None:
    now = datetime(2026, 6, 19, 12, 0, tzinfo=timezone.utc)
    payload = {
        "events": [
            {"event_type": "connection_accepted", "occurred_at": _iso(now)},
            {"event_type": "comment_posted", "occurred_at": _iso(now)},
            {"event_type": "profile_view_received", "occurred_at": _iso(now)},
        ],
        "now": _iso(now),
        "connected": True,
        "pending_days": None,
    }
    with TestClient(app) as client:
        r = client.post("/score/warmth", json=payload)
    assert r.status_code == 200
    body = r.json()
    assert body["warmth_score"] == 60
    assert body["eligible"] is True
    assert body["priority"] is True
    assert body["decay_applied"] == 0


# --- HTTP gate contract ------------------------------------------------------
def test_http_gate_screen_pass() -> None:
    record = {
        "event_type": "connection_accepted",
        "employee_count": "11-50",
        "days_since_connection_sent": "2-7d",
        "industry_band": "saas",
        "connection_degree": "2nd",
    }
    with TestClient(app) as client:
        r = client.post(
            "/gate/screen",
            json={"event_type": "connection_accepted", "record": record},
        )
    assert r.status_code == 200
    body = r.json()
    assert body["ok"] is True
    assert body["record"]["employee_count"] == "11-50"


def test_http_gate_screen_raw_int_rejected() -> None:
    record = {
        "event_type": "connection_accepted",
        "employee_count": 47,
        "days_since_connection_sent": "2-7d",
        "industry_band": "saas",
        "connection_degree": "2nd",
    }
    with TestClient(app) as client:
        r = client.post(
            "/gate/screen",
            json={"event_type": "connection_accepted", "record": record},
        )
    assert r.status_code == 422
    body = r.json()
    assert body["ok"] is False
    assert "band label" in body["reason"]


def test_http_gate_screen_undeclared_field_rejected() -> None:
    record = {
        "event_type": "connection_accepted",
        "employee_count": "11-50",
        "days_since_connection_sent": "2-7d",
        "industry_band": "saas",
        "connection_degree": "2nd",
        "full_name": "Jane Doe",
    }
    with TestClient(app) as client:
        r = client.post(
            "/gate/screen",
            json={"event_type": "connection_accepted", "record": record},
        )
    assert r.status_code == 422
    assert "undeclared fields" in r.json()["reason"]
