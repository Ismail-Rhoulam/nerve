"""Default per-tenant scoring config (weights, thresholds, point tables).

``.docs/04`` is explicit: ship the scoring tables as **config**, per-tenant
overridable, not as hard-coded constants. v0 weights/points are the exact
``.docs/04`` tables; a request may override the Fit ``weights`` per tenant. A
missing override falls back to these defaults.

Keeping these as dataclasses (not bare dicts) gives the values names, types, and
one obvious place to read the canonical numbers from the doc.
"""

from __future__ import annotations

from dataclasses import dataclass, field

# --- Fit Score (.docs/04 §1) -------------------------------------------------
#
# Signal weights (sum to 100):
#   ICP role match ............ 25
#   Company size in band ...... 15
#   Industry match ............ 15
#   Geography / language ...... 10   (hard-filter option -> score 0 if excluded)
#   Seniority ................. 15   (banded: c_level/owner 15, manager 8, ic 3)
#   LinkedIn activity level ... 10
#   Intent signals ............ 10

#: Default Fit signal weights. ``seniority`` is the 15-point cap that the
#: per-level :data:`DEFAULT_SENIORITY_POINTS` table fills.
DEFAULT_FIT_WEIGHTS: dict[str, int] = {
    "role_match": 25,
    "company_size_in_band": 15,
    "industry_match": 15,
    "geo_lang_match": 10,
    "seniority": 15,
    "activity_level": 10,
    "intent_signals": 10,
}

#: Seniority points by band (absolute points, capped by the 15-pt weight).
DEFAULT_SENIORITY_POINTS: dict[str, int] = {
    "c_level": 15,
    "owner": 15,
    "vp": 12,
    "director": 10,
    "manager": 8,
    "ic": 3,
}

#: Fit band thresholds (.docs/04 §1): >=70 priority, 50-69 standard, <50 discard.
FIT_PRIORITY_THRESHOLD: int = 70
FIT_STANDARD_THRESHOLD: int = 50


@dataclass(frozen=True)
class FitConfig:
    """Per-tenant Fit configuration with ``.docs/04`` defaults."""

    weights: dict[str, int] = field(default_factory=lambda: dict(DEFAULT_FIT_WEIGHTS))
    seniority_points: dict[str, int] = field(
        default_factory=lambda: dict(DEFAULT_SENIORITY_POINTS)
    )
    priority_threshold: int = FIT_PRIORITY_THRESHOLD
    standard_threshold: int = FIT_STANDARD_THRESHOLD

    def with_weight_overrides(self, overrides: dict[str, int] | None) -> FitConfig:
        """Return a copy with ``overrides`` merged over the default weights.

        Unknown override keys are ignored (defensive: a tenant cannot invent a
        new signal, only re-weight a declared one).
        """
        if not overrides:
            return self
        merged = dict(self.weights)
        for key, value in overrides.items():
            if key in merged:
                merged[key] = value
        return FitConfig(
            weights=merged,
            seniority_points=dict(self.seniority_points),
            priority_threshold=self.priority_threshold,
            standard_threshold=self.standard_threshold,
        )

    def with_threshold_overrides(self, overrides: dict[str, int] | None) -> FitConfig:
        """Return a copy with validated request-scoped band thresholds."""
        if not overrides:
            return self
        priority = overrides.get("qualification", self.priority_threshold)
        standard = overrides.get("standard", min(self.standard_threshold, priority))
        if not 0 <= standard <= priority <= 100:
            raise ValueError("thresholds must satisfy 0 <= standard <= qualification <= 100")
        return FitConfig(
            weights=dict(self.weights),
            seniority_points=dict(self.seniority_points),
            priority_threshold=priority,
            standard_threshold=standard,
        )


# --- Warmth Score (.docs/04 §2) ----------------------------------------------
#
# Earning events (points):
#   Accepted connection request .............. +25  (connection_accepted)
#   Replied to a comment we left ............. +20  (comment_received_reply)
#   Commented on user's content .............. +20  (comment_posted)
#   Viewed user's profile .................... +15  (profile_view_received)
#   Liked/reacted to user's content .......... +10  (post_liked)
#   Followed user / company page ............. +10  (followed)
#   We commented, no reply but they liked it .. +5  (we_commented_they_liked)
#   Connection pending > 21 days ............. -15  (applied separately)
#
# These map the .docs/03 event_type catalog onto the .docs/04 point table.

#: Warmth earning points keyed by ``event_type`` (canonical catalog names) plus
#: their human-readable aliases from the ``.docs/04`` table.
DEFAULT_WARMTH_POINTS: dict[str, int] = {
    # canonical .docs/03 event_type names
    "connection_accepted": 25,
    "comment_received_reply": 20,
    "comment_posted": 20,
    "profile_view_received": 15,
    "post_liked": 10,
    "followed": 10,
    "we_commented_they_liked": 5,
    # .docs/04 table aliases (accepted as synonyms for resilience)
    "accepted_connection": 25,
    "replied_to_comment": 20,
    "commented_on_us": 20,
    "viewed_profile": 15,
    "liked_our_content": 10,
}

#: Warmth decay: -10 points per full 14 days with no new event, floor 0.
WARMTH_DECAY_POINTS: int = 10
WARMTH_DECAY_PERIOD_DAYS: int = 14

#: One-time penalty when a connection request is pending beyond 21 days.
WARMTH_PENDING_PENALTY: int = 15
WARMTH_PENDING_PENALTY_DAYS: int = 21

#: Warmth thresholds (.docs/04 §2): >=40 eligible (with connection), >=60 priority.
WARMTH_ELIGIBLE_THRESHOLD: int = 40
WARMTH_PRIORITY_THRESHOLD: int = 60


@dataclass(frozen=True)
class WarmthConfig:
    """Per-tenant Warmth configuration with ``.docs/04`` defaults."""

    points: dict[str, int] = field(default_factory=lambda: dict(DEFAULT_WARMTH_POINTS))
    decay_points: int = WARMTH_DECAY_POINTS
    decay_period_days: int = WARMTH_DECAY_PERIOD_DAYS
    pending_penalty: int = WARMTH_PENDING_PENALTY
    pending_penalty_days: int = WARMTH_PENDING_PENALTY_DAYS
    eligible_threshold: int = WARMTH_ELIGIBLE_THRESHOLD
    priority_threshold: int = WARMTH_PRIORITY_THRESHOLD
