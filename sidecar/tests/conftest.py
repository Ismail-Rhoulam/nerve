"""Shared pytest fixtures.

The Presidio ``AnalyzerEngine`` is built once for the whole session (loading the
spaCy model is the expensive part) and reused across every test that needs the
NER path.
"""

from __future__ import annotations

import pytest

from app.gate.ner import build_analyzer


@pytest.fixture(scope="session")
def analyzer():
    """Session-scoped Presidio analyzer (built once; reused everywhere)."""
    return build_analyzer()
