"""The swappable ``Scorer`` protocol.

v0 ships weighted rules scorers (``rules.py``). After ~2-3k logged outcomes a
trained sklearn model can replace them — but only if every scorer satisfies the
*same* interface, so the FastAPI handlers and the Elixir caller never change.
That interface is :class:`Scorer`.

Fit and Warmth take different inputs and return different result shapes, so the
protocol is intentionally minimal: a ``version`` tag (for traceability — which
implementation answered) and a single ``score`` method returning a typed result.
The concrete result dataclasses live in ``rules.py`` next to their producer.
"""

from __future__ import annotations

from typing import Protocol, runtime_checkable


@runtime_checkable
class Scorer(Protocol):
    """Anything that turns a feature mapping into a score result.

    A v0 ``RulesFitScorer`` / ``RulesWarmthScorer`` and a future trained
    ``ModelScorer`` all satisfy this. Callers depend only on this protocol, so
    swapping the implementation is invisible to them.
    """

    #: Traceability tag returned on responses (e.g. ``"rules-v0"``).
    version: str

    def score(self, payload: dict) -> object:
        """Compute the score result for ``payload`` (a parsed request body)."""
        ...
