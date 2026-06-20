"""The PII Gate choke-point — the ONE function every Plane B write goes through.

Runs the three checks in cheap -> expensive order and fails closed: any failed
check raises :class:`PiiGateReject` and the record is never written.

1. :func:`~app.gate.allow_list.check_allow_list` — closed catalog + declared
   fields only (blocks free text by default).
2. :func:`check_banding` — raw numerics rejected; only band-label strings pass.
3. :func:`check_ner` — Presidio NER on declared text fields; any hit rejects and
   alerts.

The ``analyzer`` is the single ``AnalyzerEngine`` built at startup and passed in;
the gate never builds one itself.
"""

from __future__ import annotations

from presidio_analyzer import AnalyzerEngine

from . import alerting
from .allow_list import ALLOW_LIST, PiiGateReject, check_allow_list
from .ner import PII_ENTITIES, SCORE_THRESHOLD


def check_banding(table: str, record: dict) -> None:
    """Check 2: every declared ``numeric`` field must arrive already banded.

    The gate verifies a ``str`` band label arrived; it never coerces a raw int
    (that would mask a producer bug). ``bool`` is rejected too — it is an
    ``int`` subclass and is never a valid band label.

    Raises:
        PiiGateReject: a numeric field is present but not a ``str``.
    """
    for key in ALLOW_LIST[table]["numeric"]:
        if key in record:
            value = record[key]
            if isinstance(value, bool) or not isinstance(value, str):
                raise PiiGateReject(f"{key!r} must be a band label, got raw {value!r}")


def check_ner(table: str, record: dict, analyzer: AnalyzerEngine) -> None:
    """Check 3: Presidio NER scan of every declared text field.

    Only fields in the event's ``text`` set are scanned (empty by default, so
    this is a no-op for every v0 event unless a text field is deliberately
    opened). Any entity at or above :data:`SCORE_THRESHOLD` rejects the record
    and fires an ops alert.

    Raises:
        PiiGateReject: PII detected in a declared text field.
    """
    for field in ALLOW_LIST[table]["text"]:
        text = record.get(field)
        if not text:
            continue
        hits = analyzer.analyze(
            text=text,
            entities=PII_ENTITIES,
            language="en",
            score_threshold=SCORE_THRESHOLD,
        )
        if hits:
            found = sorted({hit.entity_type for hit in hits})
            alerting.alert_pii_blocked(table, field, found)
            raise PiiGateReject(f"PII in {field!r}: {found}")


def pii_gate(table: str, record: dict, analyzer: AnalyzerEngine) -> dict:
    """Run all three gate checks; return the record only if every check passes.

    Args:
        table: the ``event_type`` being written.
        record: the candidate Plane B record (banded/structured, no PII).
        analyzer: the startup-built Presidio engine.

    Returns:
        The same ``record``, certified safe for Plane B.

    Raises:
        PiiGateReject: on any failed check (fail-closed — no write happens).
    """
    check_allow_list(table, record)  # 1 — closed catalog + declared fields
    check_banding(table, record)  # 2 — raw numerics rejected
    check_ner(table, record, analyzer)  # 3 — NER on permitted text
    return record
