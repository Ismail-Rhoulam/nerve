"""Locking tests for the PII Gate — the only version of "no PII in Plane B"
that survives autonomous code generation (``.docs/03``).

Coverage:

* The four locking cases (positive / undeclared field / raw int / PII-in-text)
  run across multiple ``event_type`` families, not just one, so a regression in
  any family fails the build.
* The full ``ALLOW_LIST`` is asserted to mirror the ``.docs/03`` ``event_type``
  catalog exactly (no missing or extra event types).
* Every numeric field is asserted to reject a raw int across every event.
* The NER path rejects email / phone / URL / PERSON and fires an ops alert.
"""

from __future__ import annotations

import pytest

from app.gate.allow_list import ALLOW_LIST, PiiGateReject
from app.gate.banding import (
    EMPLOYEE_BANDS,
    RECENCY_BANDS,
    band,
)
from app.gate.pii_gate import pii_gate

# The .docs/03 MVP event_type catalog, verbatim — the closed contract.
DOCS_03_EVENT_CATALOG = {
    "suspect_imported",
    "prospect_discovered",
    "fit_scored",
    "fit_qualified",
    "fit_disqualified",
    "warming_started",
    "followed",
    "post_liked",
    "comment_drafted",
    "comment_approved",
    "comment_posted",
    "comment_received_reply",
    "comment_reply_received",
    "connection_sent",
    "connection_accepted",
    "profile_view_received",
    "content_reaction_received",
    "warmth_scored",
    "warmth_threshold_crossed",
    "message_generated",
    "message_sent",
    "followup_sent",
    "message_replied",
    "reply_classified",
    "handoff_signal_detected",
    "handoff_created",
    "handoff_acknowledged",
    "handoff_resolved",
    "automation_paused",
    "automation_resumed",
    "opt_out",
    "sql_handoff",
    "meeting_booked",
    "deal_won",
    "deal_lost",
    "account_warning",
    "account_restricted",
}


def _valid_record(event_type: str) -> dict:
    """Build a minimally valid (all-banded, no-PII) record for an event type.

    Numeric fields get band-label strings; categorical fields get a placeholder
    label; ``event_type`` carries its own type.
    """
    spec = ALLOW_LIST[event_type]
    record: dict = {"event_type": event_type}
    for key in spec["numeric"]:
        record[key] = "11-50" if "employee" in key else "2-7d"
    for key in spec["categorical"]:
        if key == "event_type":
            continue
        record[key] = "x"
    return record


# --- Catalog integrity -------------------------------------------------------
def test_allow_list_mirrors_docs_03_catalog_exactly() -> None:
    """ALLOW_LIST must cover every catalog event_type and add none of its own."""
    keys = set(ALLOW_LIST)
    assert keys == DOCS_03_EVENT_CATALOG, {
        "missing_from_allow_list": sorted(DOCS_03_EVENT_CATALOG - keys),
        "extra_in_allow_list": sorted(keys - DOCS_03_EVENT_CATALOG),
    }


def test_event_type_is_always_categorical() -> None:
    """Every event declares ``event_type`` as a categorical field."""
    for et, spec in ALLOW_LIST.items():
        assert "event_type" in spec["categorical"], et


def test_field_sets_are_disjoint() -> None:
    """An event's numeric / categorical / text sets must not overlap."""
    for et, spec in ALLOW_LIST.items():
        n, c, t = spec["numeric"], spec["categorical"], spec["text"]
        assert not (n & c), (et, "numeric/categorical overlap", n & c)
        assert not (n & t), (et, "numeric/text overlap", n & t)
        assert not (c & t), (et, "categorical/text overlap", c & t)


def test_text_sets_empty_by_default() -> None:
    """No v0 event opens a free-text surface."""
    for et, spec in ALLOW_LIST.items():
        assert spec["text"] == set(), (et, "text must be empty in v0")


# --- Locking case 1: positive (a valid record passes), across families -------
@pytest.mark.parametrize(
    "event_type",
    [
        "connection_accepted",
        "suspect_imported",
        "message_sent",
        "deal_won",
        "account_restricted",
    ],
)
def test_positive_record_passes(analyzer, event_type) -> None:
    out = pii_gate(event_type, _valid_record(event_type), analyzer)
    assert out["event_type"] == event_type


# --- Locking case 2: an undeclared field is rejected, across families --------
@pytest.mark.parametrize(
    "event_type",
    ["connection_accepted", "fit_scored", "message_replied", "account_warning"],
)
def test_undeclared_field_rejected(analyzer, event_type) -> None:
    rec = _valid_record(event_type)
    rec["full_name"] = "Jane Doe"  # raw PII field that must never be declared
    with pytest.raises(PiiGateReject, match="undeclared fields"):
        pii_gate(event_type, rec, analyzer)


# --- Undeclared *table* (unknown event_type) is rejected ---------------------
def test_unknown_event_type_rejected(analyzer) -> None:
    with pytest.raises(PiiGateReject, match="unknown event_type"):
        pii_gate("not_a_real_event", {"event_type": "not_a_real_event"}, analyzer)


# --- Locking case 3: a raw int where a band is required is rejected ----------
@pytest.mark.parametrize(
    "event_type",
    [et for et, spec in ALLOW_LIST.items() if spec["numeric"]],
)
def test_raw_int_rejected_for_every_numeric_field(analyzer, event_type) -> None:
    """Every numeric field on every event must reject a raw int."""
    spec = ALLOW_LIST[event_type]
    for numeric_field in spec["numeric"]:
        rec = _valid_record(event_type)
        rec[numeric_field] = 47  # raw count must never cross
        with pytest.raises(PiiGateReject, match="must be a band label"):
            pii_gate(event_type, rec, analyzer)


def test_raw_float_and_bool_also_rejected(analyzer) -> None:
    """Banding is str-only: floats and bools (an int subclass) are rejected."""
    rec = _valid_record("connection_accepted")
    rec["employee_count"] = 47.0
    with pytest.raises(PiiGateReject, match="must be a band label"):
        pii_gate("connection_accepted", rec, analyzer)

    rec = _valid_record("connection_accepted")
    rec["employee_count"] = True
    with pytest.raises(PiiGateReject, match="must be a band label"):
        pii_gate("connection_accepted", rec, analyzer)


# --- Locking case 4: PII in an opened text field is rejected AND alerted ------
@pytest.mark.parametrize(
    "leak",
    [
        "reach me at jane@acme.io",
        "my cell is 415-867-5309",
        "see https://linkedin.com/in/jane-doe",
        "Jane Doe accepted the request",
    ],
)
def test_pii_in_text_rejected_and_alerted(analyzer, monkeypatch, leak) -> None:
    """When a text field is opened, any PII rejects the record and fires an alert."""
    alerts: list = []
    # pii_gate calls ``alerting.alert_pii_blocked`` via the imported module
    # object, so patching the function on the alerting module is what it sees.
    monkeypatch.setattr(
        "app.gate.alerting.alert_pii_blocked",
        lambda *a: alerts.append(a),
    )
    # Temporarily open a text field so the NER path is exercised.
    monkeypatch.setitem(ALLOW_LIST["connection_accepted"], "text", {"note"})

    rec = _valid_record("connection_accepted")
    rec["note"] = leak
    with pytest.raises(PiiGateReject, match="PII in 'note'"):
        pii_gate("connection_accepted", rec, analyzer)
    assert alerts, "a blocked-PII alert must fire on every NER reject"


def test_clean_text_in_opened_field_passes(analyzer, monkeypatch) -> None:
    """A genuinely PII-free string in an opened text field passes the NER scan."""
    monkeypatch.setitem(ALLOW_LIST["connection_accepted"], "text", {"note"})
    rec = _valid_record("connection_accepted")
    rec["note"] = "great post about distributed systems"
    out = pii_gate("connection_accepted", rec, analyzer)
    assert out["note"] == "great post about distributed systems"


# --- Banding helper ----------------------------------------------------------
def test_band_maps_raw_to_label() -> None:
    assert band(47, EMPLOYEE_BANDS) == "11-50"
    assert band(5, EMPLOYEE_BANDS) == "0-10"
    assert band(5000, EMPLOYEE_BANDS) == "1000+"
    assert band(0, RECENCY_BANDS) == "0-1d"
    assert band(45, RECENCY_BANDS) == "31-90d"


def test_band_rejects_empty_table() -> None:
    with pytest.raises(ValueError):
        band(1, [])
