"""FastAPI app + lifespan for the Nerve ML + PII-Gate sidecar.

The expensive, one-time artifacts — the Presidio ``AnalyzerEngine`` (loads a
spaCy model) and the Fit/Warmth scorers — are built **once** in the ``lifespan``
context manager and attached to ``app.state``. Handlers read them from
``request.app.state``; nothing is constructed per request.

Localhost only: in Docker the process binds ``0.0.0.0`` inside the container, so
the host must publish it loopback-only (``127.0.0.1:8001:8001``). The Dockerfile
``CMD`` and the run instructions enforce that.
"""

from __future__ import annotations

import logging
from contextlib import asynccontextmanager
from collections.abc import AsyncIterator

from fastapi import FastAPI

from .gate.ner import build_analyzer, spacy_model_name
from .routes import router
from .scoring.rules import RulesFitScorer, RulesWarmthScorer

logging.basicConfig(level=logging.INFO)
logger = logging.getLogger("nerve.sidecar")


@asynccontextmanager
async def lifespan(app: FastAPI) -> AsyncIterator[None]:
    """Build the analyzer + scorers once, before any request is served."""
    logger.info("loading Presidio analyzer (spaCy model=%s)", spacy_model_name())
    app.state.analyzer = build_analyzer()
    app.state.fit_scorer = RulesFitScorer()
    app.state.warmth_scorer = RulesWarmthScorer()
    logger.info("sidecar ready: scorer=%s", app.state.fit_scorer.version)
    try:
        yield
    finally:
        app.state.analyzer = None
        app.state.fit_scorer = None
        app.state.warmth_scorer = None


app = FastAPI(
    title="nerve-sidecar",
    version="0.1.0",
    summary="Nerve PII Gate + Fit/Warmth scoring (localhost-only seam).",
    lifespan=lifespan,
)
app.include_router(router)
