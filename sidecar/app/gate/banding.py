"""Check 2 — numeric banding (raw numerics never cross; only band labels do).

Raw counts (``employee_count=47``) and exact revenue/recency figures can
re-identify a company or a person. Only the *band* label crosses into Plane B
("11-50 employees", not "47").

Division of responsibility (do not blur it):

* **Producer** calls :func:`band` to turn a raw int into its band *label*
  (a ``str``) *before* handing the record to the gate.
* **Gate** (``pii_gate.check_banding``) only *verifies* the value arrived as a
  ``str``. It never coerces a raw int — silent coercion would hide a producer
  bug and let a near-miss leak. Band at the producer, assert at the gate.

Band tables are ascending ``(lower_bound_inclusive, label)`` pairs. :func:`band`
walks them and returns the label of the highest bound the value reaches, so the
first label also covers everything below the first explicit bound.
"""

from __future__ import annotations

# --- Company size (employees) ------------------------------------------------
EMPLOYEE_BANDS: list[tuple[int, str]] = [
    (0, "0-10"),
    (11, "11-50"),
    (51, "51-200"),
    (201, "201-1000"),
    (1001, "1000+"),
]

# --- Company revenue (annual, USD) -------------------------------------------
REVENUE_BANDS: list[tuple[int, str]] = [
    (0, "<1M"),
    (1_000_000, "1M-10M"),
    (10_000_000, "10M-50M"),
    (50_000_000, "50M-250M"),
    (250_000_000, "250M+"),
]

# --- Elapsed-time recency (whole days) ---------------------------------------
RECENCY_BANDS: list[tuple[int, str]] = [
    (0, "0-1d"),
    (2, "2-7d"),
    (8, "8-30d"),
    (31, "31-90d"),
    (91, "90d+"),
]

# --- Deal size (USD) ---------------------------------------------------------
DEAL_SIZE_BANDS: list[tuple[int, str]] = [
    (0, "<5k"),
    (5_000, "5k-25k"),
    (25_000, "25k-100k"),
    (100_000, "100k+"),
]

# --- Score banding (0..100 scores into coarse buckets) -----------------------
SCORE_BANDS: list[tuple[int, str]] = [
    (0, "0-39"),
    (40, "40-59"),
    (60, "60-79"),
    (80, "80-100"),
]


def band(value: int, bands: list[tuple[int, str]]) -> str:
    """Map a raw integer to its band label.

    Args:
        value: the raw numeric to band.
        bands: ascending ``(lower_bound_inclusive, label)`` pairs; the first
            label covers everything below the first bound.

    Returns:
        The label of the highest band whose lower bound ``value`` reaches.

    Raises:
        ValueError: if ``bands`` is empty.
    """
    if not bands:
        raise ValueError("band() requires a non-empty band table")
    label = bands[0][1]
    for lo, lbl in bands:
        if value >= lo:
            label = lbl
    return label
