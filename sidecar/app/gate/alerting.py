"""Ops alerting for blocked-PII events.

``.docs/03``: an NER match must "reject the record + raise alert". The alert is a
single structured log line — no external service (the architecture forbids any
managed dependency beyond the LLM API and residential proxies). A log shipper on
the host can route ``event=pii_blocked`` lines to wherever ops watches; that is a
deployment concern, not a code dependency.

The line is emitted at ``WARNING`` on a dedicated ``nerve.pii_gate`` logger so it
is trivially greppable and alertable. It deliberately carries only metadata
(table, field, entity types) — never the offending text, which is the very PII
we are blocking.
"""

from __future__ import annotations

import json
import logging
from collections.abc import Sequence

#: Dedicated logger so blocked-PII alerts are isolated and routable.
logger = logging.getLogger("nerve.pii_gate")


def alert_pii_blocked(table: str, field: str, entities: Sequence[str]) -> None:
    """Emit a structured alert that the PII Gate blocked a write.

    Carries metadata only — never the offending text (that is the PII we block).

    Args:
        table: the ``event_type`` whose write was rejected.
        field: the declared text field that contained PII.
        entities: the Presidio entity types detected (e.g. ``["EMAIL_ADDRESS"]``).
    """
    payload = {
        "event": "pii_blocked",
        "table": table,
        "field": field,
        "entities": sorted(set(entities)),
    }
    logger.warning(json.dumps(payload, sort_keys=True))
