"""HTTP contract for the Nerve sidecar (the Elixir side calls these).

Endpoints (do not deviate — the Elixir ``Req`` client depends on these shapes):

* ``GET  /health``       -> ``{"status": "ok", "scorer": "rules-v0"}``
* ``POST /gate/screen``  -> 200 ``{"ok": true, "record": {..}}`` on pass,
  422 ``{"ok": false, "reason": str}`` on any reject (fail-closed).
* ``POST /score/fit``    -> ``{"fit_score", "band", "contributions"}``
* ``POST /score/warmth`` -> ``{"warmth_score", "decay_applied", "eligible",
  "priority"}``

Scorers and the Presidio analyzer are read off ``request.app.state`` (built once
in the lifespan), never constructed per request.
"""

from __future__ import annotations

from typing import Any

from fastapi import APIRouter, Request
from fastapi.responses import JSONResponse
from pydantic import BaseModel, ConfigDict, Field

from .gate import PiiGateReject, pii_gate
from .scoring.config import FitConfig

router = APIRouter()


# --- /health -----------------------------------------------------------------
class HealthResponse(BaseModel):
    status: str
    scorer: str


@router.get("/health", response_model=HealthResponse)
def health(request: Request) -> HealthResponse:
    """Liveness + which scorer version is serving."""
    return HealthResponse(status="ok", scorer=request.app.state.fit_scorer.version)


# --- /gate/screen ------------------------------------------------------------
class ScreenRequest(BaseModel):
    event_type: str = Field(..., min_length=1)
    record: dict[str, Any]


class ScreenPass(BaseModel):
    ok: bool = True
    record: dict[str, Any]


class ScreenReject(BaseModel):
    ok: bool = False
    reason: str


@router.post("/gate/screen")
def gate_screen(req: ScreenRequest, request: Request) -> JSONResponse:
    """Run a candidate Plane B record through the PII Gate.

    Returns 200 with the normalised record on pass, or 422 with a reason on any
    reject. Fail-closed: any :class:`PiiGateReject` becomes a 422, never a write.
    """
    analyzer = request.app.state.analyzer
    try:
        safe = pii_gate(req.event_type, dict(req.record), analyzer)
    except PiiGateReject as exc:
        return JSONResponse(
            status_code=422,
            content=ScreenReject(reason=str(exc)).model_dump(),
        )
    return JSONResponse(
        status_code=200,
        content=ScreenPass(record=safe).model_dump(),
    )


# --- /score/fit --------------------------------------------------------------
class FitFeatures(BaseModel):
    # Permit forward-compatible extra feature keys; the scorer reads what it knows.
    model_config = ConfigDict(extra="allow")

    role_match: float = 0.0
    company_size_in_band: float = 0.0
    industry_match: float = 0.0
    geo_lang_match: float = 0.0
    seniority: str = "ic"
    activity_level: float = 0.0
    intent_signals: float = 0.0
    hard_filter_excluded: bool = False


class FitRequest(BaseModel):
    features: FitFeatures
    weights: dict[str, int] | None = None
    thresholds: dict[str, int] | None = None
    exclusions: dict[str, list[Any]] | None = None


class FitResponse(BaseModel):
    fit_score: int = Field(ge=0, le=100)
    band: str
    contributions: dict[str, float]


@router.post("/score/fit", response_model=FitResponse)
def score_fit(req: FitRequest, request: Request) -> FitResponse:
    """Score Fit. A per-tenant ``weights`` override re-weights declared signals."""
    base_scorer = request.app.state.fit_scorer
    if req.weights or req.thresholds:
        config: FitConfig = base_scorer.config.with_weight_overrides(req.weights)
        config = config.with_threshold_overrides(req.thresholds)
        scorer = type(base_scorer)(config=config, version=base_scorer.version)
    else:
        scorer = base_scorer

    features = req.features.model_dump()
    if req.exclusions:
        features["hard_filter_excluded"] = any(
            features.get(key) in excluded_values
            for key, excluded_values in req.exclusions.items()
        )

    result = scorer.score({"features": features})
    return FitResponse(
        fit_score=result.fit_score,
        band=result.band,
        contributions=result.contributions,
    )


# --- /score/warmth -----------------------------------------------------------
class WarmthEvent(BaseModel):
    event_type: str
    occurred_at: str


class WarmthRequest(BaseModel):
    events: list[WarmthEvent] = Field(default_factory=list)
    now: str
    connected: bool = False
    pending_days: int | None = None


class WarmthResponse(BaseModel):
    warmth_score: int = Field(ge=0, le=100)
    decay_applied: int = Field(ge=0)
    eligible: bool
    priority: bool


@router.post("/score/warmth", response_model=WarmthResponse)
def score_warmth(req: WarmthRequest, request: Request) -> WarmthResponse:
    """Score Warmth: event points − decay − pending penalty, with threshold flags."""
    scorer = request.app.state.warmth_scorer
    result = scorer.score(
        {
            "events": [e.model_dump() for e in req.events],
            "now": req.now,
            "connected": req.connected,
            "pending_days": req.pending_days,
        }
    )
    return WarmthResponse(
        warmth_score=result.warmth_score,
        decay_applied=result.decay_applied,
        eligible=result.eligible,
        priority=result.priority,
    )
