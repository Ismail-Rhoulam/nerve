"""Nerve ML + PII-Gate sidecar.

One of the two permitted language seams in the Nerve modular monolith
(``CLAUDE.md`` architecture laws). A single localhost-only FastAPI service that
does two jobs:

1. **The PII Gate** — the one-way, fail-closed valve into the PII-free Plane B
   learning store (``.docs/03-data-model.md``).
2. **Fit / Warmth scoring** — a non-LLM weighted rules engine v0 behind a
   swappable ``Scorer`` interface (``.docs/04-scoring.md``).

The service is stateless: it never touches Postgres. Elixir owns all DB writes.
"""

__all__ = ["__version__"]

__version__ = "0.1.0"
