#!/usr/bin/env python3
"""Reject dependencies that violate Nerve's self-hosted architecture.

The project is intentionally Postgres/Timescale + Oban, with browser/Python
sidecars only. This guard keeps managed databases, external queues, and second
datastores out of manifests and compose files.
"""

import json
import re
import sys


FORBIDDEN = {
    "external queue/broker": [
        r"\bredis\b",
        r"\bredix\b",
        r"\brabbitmq\b",
        r"\bamqp\b",
        r"\bkafka\b",
        r"\bnats\b",
        r"\bsqs\b",
        r"\bcelery\b",
        r"\brq\b",
        r"\bdramatiq\b",
    ],
    "second datastore/search/vector service": [
        r"\bmongodb\b",
        r"\bmysql\b",
        r"\bmariadb\b",
        r"\bsqlite\b",
        r"\belasticsearch\b",
        r"\bopensearch\b",
        r"\bqdrant\b",
        r"\bpinecone\b",
        r"\bweaviate\b",
        r"\bchroma(db)?\b",
    ],
    "managed backend dependency": [
        r"\bsupabase\b",
        r"\bfirebase\b",
        r"\bdynamodb\b",
        r"\bcloud\s*pub/sub\b",
        r"\bpubsub\b",
    ],
}


ALLOW = [
    r"\boban\b",  # Postgres-backed queue, intentionally allowed.
    r"\bpostgrex\b",
    r"\bpostgres\b",
    r"\btimescale(db)?\b",
]


def deny(reason: str) -> None:
    print(
        json.dumps(
            {
                "hookSpecificOutput": {
                    "permissionDecision": "deny",
                    "permissionDecisionReason": reason,
                }
            }
        )
    )


def main() -> int:
    payload = json.load(sys.stdin)
    tool_input = payload.get("tool_input", {})
    path = tool_input.get("file_path", "<unknown>")
    content = tool_input.get("content", "").lower()

    for allowed in ALLOW:
        content = re.sub(allowed, "", content, flags=re.IGNORECASE)

    hits = []
    for category, patterns in FORBIDDEN.items():
        for pattern in patterns:
            if re.search(pattern, content, flags=re.IGNORECASE):
                hits.append(f"{category}: /{pattern}/")

    if hits:
        deny(
            f"{path} introduces a forbidden dependency for Nerve's MVP architecture. "
            f"Use Postgres/Timescale + Oban and local sidecars only. Matches: {', '.join(hits)}"
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
