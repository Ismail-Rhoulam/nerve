"""v0 weighted rules scorers for Fit and Warmth (``.docs/04``).

Both satisfy the :class:`~app.scoring.base.Scorer` protocol so a trained model
can replace either without touching callers. Each ``score`` returns a typed
result dataclass that the route layer serialises to the HTTP contract.

Fit (static): weighted sum of normalised signals + seniority points, hard geo
filter, banded to priority/standard/discard.

Warmth (dynamic): sum of event points − decay (−10 per full 14 idle days,
floor 0) − a one-time pending-over-21-days penalty, banded against the
eligible/priority thresholds, with ``eligible`` additionally requiring a live
connection.
"""

from __future__ import annotations

from dataclasses import dataclass, field
from datetime import datetime, timezone

from .config import FitConfig, WarmthConfig


# --- Fit ---------------------------------------------------------------------
@dataclass(frozen=True)
class FitResult:
    """Result of a Fit score computation (serialised by the route layer)."""

    fit_score: int
    band: str
    contributions: dict[str, float]


def _as_unit(value: object) -> float:
    """Coerce a feature value to a 0..1 multiplier.

    Accepts a bool, a 0/1 int, or a float share in ``[0, 1]``. Values outside
    ``[0, 1]`` are clamped — a signal can never contribute more than its weight.
    """
    if isinstance(value, bool):
        return 1.0 if value else 0.0
    try:
        f = float(value)  # type: ignore[arg-type]
    except (TypeError, ValueError):
        return 0.0
    return max(0.0, min(1.0, f))


def fit_band(score: float, config: FitConfig) -> str:
    """Band a Fit score: >=70 priority, 50-69 standard, <50 discard."""
    if score >= config.priority_threshold:
        return "priority"
    if score >= config.standard_threshold:
        return "standard"
    return "discard"


@dataclass
class RulesFitScorer:
    """Weighted-rules Fit scorer (``.docs/04`` §1).

    Feature contract (the HTTP ``/score/fit`` body's ``features``):

    * ``role_match``           — 0..1 (ICP title-taxonomy match strength)
    * ``company_size_in_band`` — 0/1
    * ``industry_match``       — 0/1
    * ``geo_lang_match``       — 0/1
    * ``seniority``            — band label (``"c_level"`` | ``"manager"`` | ...)
    * ``activity_level``       — 0..1 (recent LinkedIn activity)
    * ``intent_signals``       — 0..1 (share of intent signals present)
    * ``hard_filter_excluded`` — optional bool; ``True`` => score 0 (hard geo/lang
      filter, ``.docs/04``: "Hard-filter option (score 0 if outside)")
    """

    config: FitConfig = field(default_factory=FitConfig)
    version: str = "rules-v0"

    def score(self, payload: dict) -> FitResult:
        """Compute the Fit score, band, and per-signal contributions."""
        features = payload.get("features", payload)

        # Hard geo/language filter: outside the target -> score 0 outright.
        if features.get("hard_filter_excluded"):
            return FitResult(
                fit_score=0,
                band=fit_band(0.0, self.config),
                contributions={k: 0.0 for k in self.config.weights},
            )

        contributions: dict[str, float] = {}
        weights = self.config.weights

        # Seniority is a banded point lookup capped by its weight (default 15).
        seniority_band = str(features.get("seniority", "ic"))
        seniority_cap = weights.get("seniority", 0)
        seniority_points = self.config.seniority_points.get(seniority_band, 0)
        contributions["seniority"] = float(min(seniority_points, seniority_cap))

        # Every other signal is weight * normalised-strength.
        for signal, weight in weights.items():
            if signal == "seniority":
                continue
            contributions[signal] = round(weight * _as_unit(features.get(signal)), 4)

        raw_total = sum(contributions.values())
        score = int(round(max(0.0, min(100.0, raw_total))))
        return FitResult(
            fit_score=score,
            band=fit_band(score, self.config),
            contributions=contributions,
        )


# --- Warmth ------------------------------------------------------------------
@dataclass(frozen=True)
class WarmthResult:
    """Result of a Warmth score computation (serialised by the route layer)."""

    warmth_score: int
    decay_applied: int
    eligible: bool
    priority: bool


def _parse_ts(value: str) -> datetime:
    """Parse an ISO-8601 timestamp, normalising to an aware UTC datetime.

    A trailing ``Z`` is accepted; a naive timestamp is assumed to be UTC.
    """
    text = value.strip()
    if text.endswith(("Z", "z")):
        text = text[:-1] + "+00:00"
    dt = datetime.fromisoformat(text)
    if dt.tzinfo is None:
        return dt.replace(tzinfo=timezone.utc)
    return dt.astimezone(timezone.utc)


@dataclass
class RulesWarmthScorer:
    """Event-driven Warmth scorer with decay (``.docs/04`` §2).

    Request contract (the HTTP ``/score/warmth`` body):

    * ``events``        — ``[{"event_type": str, "occurred_at": iso8601}, ...]``
    * ``now``           — iso8601 reference time for decay
    * ``connected``     — bool (a live accepted connection exists)
    * ``pending_days``  — int | None (days a connection request has been pending)

    Score = sum(event points) − decay − pending penalty, floored at 0, capped at
    100. ``eligible`` = score >= 40 AND ``connected``. ``priority`` = score >= 60.
    """

    config: WarmthConfig = field(default_factory=WarmthConfig)
    version: str = "rules-v0"

    def score(self, payload: dict) -> WarmthResult:
        """Compute the Warmth score, decay applied, and threshold flags."""
        events = payload.get("events") or []
        now = _parse_ts(payload["now"])
        connected = bool(payload.get("connected", False))
        pending_days = payload.get("pending_days")

        raw = sum(self.config.points.get(str(e.get("event_type")), 0) for e in events)

        # Decay: -10 per FULL decay period since the most recent event. With no
        # events there is nothing to decay (raw is 0 anyway).
        decay = 0
        timestamps = [
            _parse_ts(e["occurred_at"]) for e in events if e.get("occurred_at")
        ]
        if timestamps:
            last_event = max(timestamps)
            idle_seconds = (now - last_event).total_seconds()
            idle_days = max(0, int(idle_seconds // 86_400))
            periods = idle_days // self.config.decay_period_days
            decay = self.config.decay_points * periods

        # One-time pending-over-21-days penalty.
        pending_penalty = 0
        if (
            isinstance(pending_days, (int, float))
            and not isinstance(pending_days, bool)
            and pending_days > self.config.pending_penalty_days
        ):
            pending_penalty = self.config.pending_penalty

        score_float = raw - decay - pending_penalty
        score = int(max(0, min(100, round(score_float))))

        eligible = score >= self.config.eligible_threshold and connected
        priority = score >= self.config.priority_threshold
        return WarmthResult(
            warmth_score=score,
            decay_applied=int(decay),
            eligible=eligible,
            priority=priority,
        )
