#!/usr/bin/env python3
"""Require forced RLS for tenant-scoped Plane A migration tables."""

import json
import re
import sys


def normalize(value: str) -> str:
    return re.sub(r"\s+", " ", value.lower())


def created_tables(content: str) -> list[tuple[str, str]]:
    pattern = re.compile(r"create\s+table\(:([a-z0-9_]+).*?\)\s+do", re.IGNORECASE | re.DOTALL)
    matches = list(pattern.finditer(content))
    tables = []

    for index, match in enumerate(matches):
        end = matches[index + 1].start() if index + 1 < len(matches) else len(content)
        tables.append((match.group(1), content[match.start() : end]))

    return tables


def tables_in_loop(content: str) -> set[str]:
    tables = set()
    for match in re.finditer(r"for\s+table\s+<-\s+\[(.*?)\]\s+do", content, re.IGNORECASE | re.DOTALL):
        tables.update(re.findall(r'"([a-z0-9_]+)"', match.group(1), re.IGNORECASE))
    return tables


def has_sql_for_table(content: str, table: str, literal_sql: str, interpolated_sql: str) -> bool:
    compact = normalize(content)
    if normalize(literal_sql.format(table=table)) in compact:
        return True

    if table in tables_in_loop(content) and normalize(interpolated_sql) in compact:
        return True

    return False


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
    content = tool_input.get("content", "")

    failures = []
    for table, block in created_tables(content):
        if not re.search(r"add\s+:tenant_id\b", block, re.IGNORECASE):
            continue

        checks = [
            (
                "ENABLE ROW LEVEL SECURITY",
                "ALTER TABLE {table} ENABLE ROW LEVEL SECURITY",
                "ALTER TABLE #{table} ENABLE ROW LEVEL SECURITY",
            ),
            (
                "FORCE ROW LEVEL SECURITY",
                "ALTER TABLE {table} FORCE ROW LEVEL SECURITY",
                "ALTER TABLE #{table} FORCE ROW LEVEL SECURITY",
            ),
            (
                "tenant_isolation policy",
                "CREATE POLICY tenant_isolation ON {table}",
                "CREATE POLICY tenant_isolation ON #{table}",
            ),
            (
                "nerve_app DML grant",
                "GRANT SELECT, INSERT, UPDATE, DELETE ON {table} TO nerve_app",
                "GRANT SELECT, INSERT, UPDATE, DELETE ON #{table} TO nerve_app",
            ),
        ]

        missing = [
            label
            for label, literal, interpolated in checks
            if not has_sql_for_table(content, table, literal, interpolated)
        ]

        if missing:
            failures.append(f"{table}: missing {', '.join(missing)}")

    if failures:
        deny(
            f"{path} creates tenant-scoped Plane A table(s) without forced RLS: "
            + "; ".join(failures)
        )

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
