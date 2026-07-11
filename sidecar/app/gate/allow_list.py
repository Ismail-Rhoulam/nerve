"""Check 1 — the schema allow-list (the closed contract).

The ``ALLOW_LIST`` is the *only* set of fields permitted into Plane B, keyed by
``event_type``. It must mirror the ``event_type`` catalog in
``.docs/03-data-model.md`` exactly — every catalog entry has a row here, and an
``event_type`` not in this dict is rejected as ``unknown`` (closed catalog,
fail-closed).

Each event declares three disjoint field sets:

* ``numeric``     — values that MUST arrive already banded (a ``str`` band
  label, never a raw int). Banding happens at the producer; the gate only
  *verifies* a band arrived (``banding.py``). Raw counts/revenue re-identify;
  bands do not.
* ``categorical`` — closed-vocabulary labels (``event_type`` itself, industry
  band, connection degree, reply class, ...). Structured, low-cardinality, no
  free text.
* ``text``        — free-text fields that are NER-scanned (``ner.py``). This is
  ``set()`` by default for every event: free text is how names/emails leak, so
  no event opens a text surface in v0. Any field placed here becomes a live PII
  surface and is scanned on every write.

``event_type`` is always part of ``categorical`` because the record carries its
own type label and that label must itself be allow-listed.
"""

from __future__ import annotations


class PiiGateReject(Exception):
    """Raised on any failed gate check.

    Fail-closed: when this is raised the record is dropped and never written to
    Plane B. The HTTP layer maps it to ``422 {"ok": false, "reason": ...}``.
    """


# The shared categorical keys every event row carries. Pulled out so the closed
# catalog below stays readable and consistent. These are universal, PII-free
# STRUCTURAL labels the Elixir producers stamp on events (.docs/03 "categorical"
# channel) — closed-vocabulary / booleans, never free text, never raw numerics,
# so they are not a PII surface. `direction` (inbound/outbound) drives warmth
# attribution; the rest are score bands / reply classes / provenance.
_BASE_CATEGORICAL: frozenset[str] = frozenset(
    {
        "event_type",
        "direction",
        "source",
        "band",
        "generated_by",
        "classification",
        "warmth_eligible",
        "priority",
    }
)

_WORKFLOW_CATEGORICAL: frozenset[str] = frozenset(
    {"stage", "workflow_status", "pause_reason"}
)

_CRM_CATEGORICAL: frozenset[str] = frozenset(
    {"crm_system", "crm_action", "crm_result", "crm_ref_state", "failure_kind"}
)

# Banded numerics that recur across many event families. Declared per-event
# (never globally) so each event's surface is explicit and auditable.
#   employee_count          -> EMPLOYEE_BANDS   (company size)
#   revenue                 -> REVENUE_BANDS    (company revenue)
#   days_since_*            -> RECENCY_BANDS    (elapsed-time recency)

#: The closed Plane B contract. Keys mirror the ``.docs/03`` ``event_type``
#: catalog (v0) one-for-one. Values are the three field sets for that event.
ALLOW_LIST: dict[str, dict[str, set[str]]] = {
    # --- Intake / fit -------------------------------------------------------
    "suspect_imported": {
        "numeric": {"employee_count", "revenue"},
        "categorical": set(_BASE_CATEGORICAL)
        | {
            "industry_band",
            "seniority_band",
            "geo_band",
            "source_band",
            "signal_type",
            "discovery_reason",
        },
        "text": set(),
    },
    "fit_scored": {
        "numeric": {"fit_score_band", "employee_count", "revenue"},
        "categorical": set(_BASE_CATEGORICAL)
        | {
            "industry_band",
            "seniority_band",
            "fit_band",
            "role_match",
            "company_size_match",
            "industry_match",
            "geo_lang_match",
            "activity_level",
            "intent_signal_level",
            "signal_type",
            "source_band",
            "discovery_reason",
        },
        "text": set(),
    },
    # --- Engagement sequence (warmth-earning, non-message) ------------------
    "followed": {
        "numeric": set(),
        "categorical": set(_BASE_CATEGORICAL) | {"follow_target"},
        "text": set(),
    },
    "post_liked": {
        "numeric": {"days_since_post"},
        "categorical": set(_BASE_CATEGORICAL) | {"content_type"},
        "text": set(),
    },
    "comment_drafted": {
        "numeric": set(),
        "categorical": set(_BASE_CATEGORICAL)
        | {"content_type", "draft_source", "language", "formality"},
        "text": set(),
    },
    "comment_approved": {
        "numeric": {"days_since_drafted"},
        "categorical": set(_BASE_CATEGORICAL) | {"approver_role"},
        "text": set(),
    },
    "comment_posted": {
        "numeric": set(),
        "categorical": set(_BASE_CATEGORICAL) | {"content_type"},
        "text": set(),
    },
    "comment_received_reply": {
        "numeric": {"days_since_comment"},
        "categorical": set(_BASE_CATEGORICAL) | {"reply_sentiment_band"},
        "text": set(),
    },
    # --- Connection lifecycle ----------------------------------------------
    "connection_sent": {
        "numeric": {"employee_count"},
        "categorical": set(_BASE_CATEGORICAL)
        | {"industry_band", "connection_degree", "note_present"},
        "text": set(),
    },
    "connection_accepted": {
        "numeric": {"employee_count", "days_since_connection_sent"},
        "categorical": set(_BASE_CATEGORICAL) | {"industry_band", "connection_degree"},
        "text": set(),
    },
    "profile_view_received": {
        "numeric": set(),
        "categorical": set(_BASE_CATEGORICAL) | {"viewer_degree"},
        "text": set(),
    },
    # --- Warmth / threshold -------------------------------------------------
    "warmth_threshold_crossed": {
        "numeric": {"warmth_score_band"},
        "categorical": set(_BASE_CATEGORICAL) | {"threshold_kind"},
        "text": set(),
    },
    # --- Messaging (human-gated) -------------------------------------------
    "message_sent": {
        "numeric": {"days_since_connection_accepted"},
        "categorical": set(_BASE_CATEGORICAL)
        | {"language", "formality", "has_question", "cta_type"},
        "text": set(),
    },
    "message_replied": {
        "numeric": {"days_since_message_sent"},
        "categorical": set(_BASE_CATEGORICAL) | {"reply_sentiment_band"},
        "text": set(),
    },
    "reply_classified": {
        "numeric": set(),
        "categorical": set(_BASE_CATEGORICAL)
        | {"reply_class", "buying_intent", "confidence_band"},
        "text": set(),
    },
    # --- Funnel / outcomes --------------------------------------------------
    "sql_handoff": {
        "numeric": {"days_since_first_touch"},
        "categorical": set(_BASE_CATEGORICAL)
        | {"handoff_reason", "crm_system", "crm_ref_state"},
        "text": set(),
    },
    "crm_sync_succeeded": {
        "numeric": set(),
        "categorical": set(_BASE_CATEGORICAL) | set(_CRM_CATEGORICAL),
        "text": set(),
    },
    "crm_sync_failed": {
        "numeric": set(),
        "categorical": set(_BASE_CATEGORICAL) | set(_CRM_CATEGORICAL),
        "text": set(),
    },
    "meeting_booked": {
        "numeric": {"days_since_sql_handoff"},
        "categorical": set(_BASE_CATEGORICAL) | {"meeting_kind"},
        "text": set(),
    },
    "deal_won": {
        "numeric": {"deal_size_band", "days_since_first_touch"},
        "categorical": set(_BASE_CATEGORICAL) | {"industry_band"},
        "text": set(),
    },
    "deal_lost": {
        "numeric": {"days_since_first_touch"},
        "categorical": set(_BASE_CATEGORICAL) | {"loss_reason", "industry_band"},
        "text": set(),
    },
    # --- Account-safety signals (first-class; train the ban-risk model) -----
    "account_warning": {
        "numeric": {"days_since_account_active"},
        "categorical": set(_BASE_CATEGORICAL) | {"warning_kind", "severity_band"},
        "text": set(),
    },
    "account_restricted": {
        "numeric": {"days_since_account_active"},
        "categorical": set(_BASE_CATEGORICAL) | {"restriction_kind", "severity_band"},
        "text": set(),
    },
    # --- Workflow audit -----------------------------------------------------
    "workflow_started": {
        "numeric": set(),
        "categorical": set(_BASE_CATEGORICAL) | set(_WORKFLOW_CATEGORICAL),
        "text": set(),
    },
    "workflow_paused": {
        "numeric": set(),
        "categorical": set(_BASE_CATEGORICAL) | set(_WORKFLOW_CATEGORICAL),
        "text": set(),
    },
    "workflow_resumed": {
        "numeric": set(),
        "categorical": set(_BASE_CATEGORICAL) | set(_WORKFLOW_CATEGORICAL),
        "text": set(),
    },
    "workflow_frozen": {
        "numeric": set(),
        "categorical": set(_BASE_CATEGORICAL) | set(_WORKFLOW_CATEGORICAL),
        "text": set(),
    },
}


def check_allow_list(table: str, record: dict) -> None:
    """Check 1: closed catalog + declared-fields-only. Cheapest; runs first.

    Rejects an unknown ``event_type`` (closed catalog) and any field not
    declared in that event's ``numeric | categorical | text`` sets. Free text is
    blocked by default because no event declares a ``text`` field.

    Raises:
        PiiGateReject: unknown table, or any undeclared field present.
    """
    spec = ALLOW_LIST.get(table)
    if spec is None:
        raise PiiGateReject(f"unknown event_type {table!r}")
    allowed = spec["numeric"] | spec["categorical"] | spec["text"]
    extra = set(record) - allowed
    if extra:
        raise PiiGateReject(f"undeclared fields: {sorted(extra)}")
