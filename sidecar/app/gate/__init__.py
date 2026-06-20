"""The PII Gate — the single fail-closed choke-point into Plane B.

Every write into the PII-free Learning Plane passes through :func:`pii_gate`,
which runs three ordered checks (cheap -> expensive):

1. schema allow-list   (``allow_list.py``)
2. numeric banding     (``banding.py``)
3. Presidio NER scan   (``ner.py``)

Default is *deny*. An unknown ``event_type``, an undeclared field, a raw numeric
where a band is required, or any NER hit rejects the record — it is never
written. See ``.docs/03-data-model.md`` and ``CLAUDE.md`` (hard rules).
"""

from .allow_list import ALLOW_LIST, PiiGateReject
from .pii_gate import pii_gate

__all__ = ["ALLOW_LIST", "PiiGateReject", "pii_gate"]
