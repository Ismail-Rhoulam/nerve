"""Check 3 — Presidio NER scan of permitted text fields.

Built **once** at sidecar startup (FastAPI ``lifespan`` -> ``app.state.analyzer``)
because constructing the ``AnalyzerEngine`` loads a spaCy model (seconds). Never
build it per request.

The spaCy model is chosen via the ``SPACY_MODEL`` env var (default
``en_core_web_lg`` for production). Tests run with ``en_core_web_sm`` to keep the
image small while still exercising the regex recognizers (email / phone / URL,
which need no model) plus ``PERSON`` (which the small model still detects).

We restrict ``analyze(entities=...)`` to ``PII_ENTITIES`` and trim the
``RecognizerRegistry`` to the recognizers that can emit those entities — fewer
recognizers means a faster scan and fewer false positives (e.g. ``DATE_TIME``,
``NRP``). ``score_threshold`` is passed *into* ``analyze()`` (the documented
path), never post-filtered.
"""

from __future__ import annotations

import os

from presidio_analyzer import AnalyzerEngine, RecognizerRegistry
from presidio_analyzer.nlp_engine import NlpEngineProvider

#: Entities the gate rejects on. All are Presidio global defaults.
PII_ENTITIES: list[str] = [
    "EMAIL_ADDRESS",
    "PHONE_NUMBER",
    "PERSON",
    "URL",
    "LOCATION",
    "IP_ADDRESS",
    "CREDIT_CARD",
    "US_SSN",
]

#: Reject at or above this confidence. Passed into ``analyze()`` directly.
SCORE_THRESHOLD: float = 0.5

#: spaCy model name. Production default is the large model; tests override to the
#: small model via the ``SPACY_MODEL`` env var.
DEFAULT_SPACY_MODEL: str = "en_core_web_lg"


def spacy_model_name() -> str:
    """Resolve the spaCy model name from the ``SPACY_MODEL`` env var."""
    return os.environ.get("SPACY_MODEL", DEFAULT_SPACY_MODEL).strip() or (
        DEFAULT_SPACY_MODEL
    )


def build_analyzer(model_name: str | None = None) -> AnalyzerEngine:
    """Construct the Presidio ``AnalyzerEngine`` once, at sidecar startup.

    Args:
        model_name: spaCy model to load; defaults to :func:`spacy_model_name`.

    Returns:
        An ``AnalyzerEngine`` whose registry is trimmed to recognizers that emit
        one of :data:`PII_ENTITIES`.
    """
    model = model_name or spacy_model_name()
    nlp_engine = NlpEngineProvider(
        nlp_configuration={
            "nlp_engine_name": "spacy",
            "models": [{"lang_code": "en", "model_name": model}],
        }
    ).create_engine()

    registry = RecognizerRegistry()
    registry.load_predefined_recognizers(languages=["en"])

    wanted = set(PII_ENTITIES)
    for recognizer in list(registry.recognizers):
        supported = set(getattr(recognizer, "supported_entities", []))
        if not (supported & wanted):
            registry.remove_recognizer(recognizer)

    return AnalyzerEngine(
        nlp_engine=nlp_engine,
        registry=registry,
        supported_languages=["en"],
    )
