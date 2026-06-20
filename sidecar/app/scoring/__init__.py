"""Fit / Warmth scoring — non-LLM weighted rules engine (v0).

Two separate scores, never merged (``.docs/04-scoring.md``):

* **Fit** (static): "Should we spend actions on this person at all?"
* **Warmth** (dynamic): "Have they earned a direct message yet?"

v0 is a weighted rules engine — a model on zero data is theater. Every scorer
sits behind the :class:`~app.scoring.base.Scorer` protocol so a trained
sklearn model can replace the rules later without changing any caller.
"""

from .base import Scorer
from .config import FitConfig, WarmthConfig
from .rules import RulesFitScorer, RulesWarmthScorer

__all__ = [
    "Scorer",
    "FitConfig",
    "WarmthConfig",
    "RulesFitScorer",
    "RulesWarmthScorer",
]
