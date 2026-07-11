#!/usr/bin/env python3
"""Require tenant-scoped Plane A migration tables to use forced RLS."""

import json
import re
import sys


def normalize(value: str) -> str:
    return re.sub(r"\s+", " ", value.lower())


def created_tables(content: str) -> list[str]:
    return re.findall(r"create\s+table\(:([a-z0-9_]+).*?\)\s+do", content, re.I | re.S)


def tenant_tables(content: str) -> set[str]:
    tables = set()
    pattern = re.compile(r"create\s+table\(:([a-z0-9_]+).*?\)\s+do(.*?)\n\s*end", re.I | re.S)
    for table, block in pattern.findall(content):
        if re.search(r"add\s+:tenant_id\b", block, re.I):
            tables.add(table)
    return tables


def loop_tables(content: str) -> set[str]:
    tables = set()
    attributes = {
        name: set(re.findall(r"[a-z][a-z0-9_]*", value))
        for name, value in re.findall(r"@(\w+)\s+~w\(([^)]*)\)", content, re.I | re.S)
    }
    attributes.update(
        {
            name: set(re.findall(r":([a-z][a-z0-9_]*)", value))
            for name, value in re.findall(r"@(\w+)\s+\[([^]]*)\]", content, re.I | re.S)
        }
    )

    for source in re.findall(r"for\s+table\s+<-\s+([^\n]+)\s+do", content, re.I):
        tables.update(re.findall(r'"([a-z0-9_]+)"', source, re.I))
        attribute = re.search(r"@(\w+)", source)
        if attribute:
            tables.update(attributes.get(attribute.group(1), set()))

    for attribute in re.findall(r"Enum\.each\(@(\w+),\s*&[a-z0-9_]+/1\)", content, re.I):
        tables.update(attributes.get(attribute, set()))
    return tables


def has_protection(content: str, table: str, literal: str, interpolated: str) -> bool:
    compact = normalize(content)
    if normalize(literal.format(table=table)) in compact:
        return True
    return table in loop_tables(content) and normalize(interpolated) in compact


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

    checks = [
        ("ENABLE ROW LEVEL SECURITY", "ALTER TABLE {table} ENABLE ROW LEVEL SECURITY", "ALTER TABLE #{table} ENABLE ROW LEVEL SECURITY"),
        ("FORCE ROW LEVEL SECURITY", "ALTER TABLE {table} FORCE ROW LEVEL SECURITY", "ALTER TABLE #{table} FORCE ROW LEVEL SECURITY"),
        ("tenant_isolation policy", "CREATE POLICY tenant_isolation ON {table}", "CREATE POLICY tenant_isolation ON #{table}"),
        (
            "fail-closed missing tenant setting",
            "current_setting('app.current_tenant', true)",
            "current_setting('app.current_tenant', true)",
        ),
        ("nerve_app DML grant", "GRANT SELECT, INSERT, UPDATE, DELETE ON {table} TO nerve_app", "GRANT SELECT, INSERT, UPDATE, DELETE ON #{table} TO nerve_app"),
    ]

    for table in sorted(tenant_tables(content)):
        missing = [
            label
            for label, literal, interpolated in checks
            if not has_protection(content, table, literal, interpolated)
        ]
        if missing:
            failures.append(f"{table}: missing {', '.join(missing)}")

    if failures:
        deny(f"{path} creates tenant-scoped Plane A tables without forced RLS: " + "; ".join(failures))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
