#!/usr/bin/env python3
"""CI driver for the edit-time PreToolUse guards (.claude/hooks/*.py).

The hooks block bad Write/Edit calls during development; this runs the SAME logic
over the committed tree so the invariant is a build failure, not just a local
nicety. For each matching file it synthesizes the hook's `tool_input` JSON, pipes
it through the hook, and fails (exit 1) if the hook returns a `deny` decision.

Usage:
    guard_runner.py forbidden-dependency-guard.py <glob> [<glob> ...]
    guard_runner.py rls-migration-guard.py priv/repo/migrations/*.exs
"""

import json
import pathlib
import subprocess
import sys

HOOK_DIR = pathlib.Path(__file__).resolve().parent
SKIP_PARTS = {".git", "_build", "deps", "node_modules", "dist", ".tmp", "tmp"}


def check(hook: str, path: str) -> str | None:
    payload = json.dumps(
        {
            "tool_input": {
                "file_path": path,
                "content": pathlib.Path(path).read_text(encoding="utf-8"),
            }
        }
    )
    out = subprocess.run(
        [sys.executable, str(HOOK_DIR / hook)],
        input=payload,
        capture_output=True,
        text=True,
        check=True,
    ).stdout.strip()
    if not out:
        return None
    decision = json.loads(out).get("hookSpecificOutput", {})
    if decision.get("permissionDecision") == "deny":
        return decision.get("permissionDecisionReason", "denied")
    return None


def main() -> int:
    hook, globs = sys.argv[1], sys.argv[2:]
    failed = False
    for pattern in globs:
        for path in sorted(pathlib.Path().glob(pattern)):
            if not path.is_file():
                continue
            if any(part in SKIP_PARTS for part in path.parts):
                continue
            reason = check(hook, str(path))
            if reason:
                failed = True
                print(f"::error file={path}::{path}\n{reason}\n", file=sys.stderr)
    if failed:
        print(f"FAIL — {hook} denied one or more files above.", file=sys.stderr)
        return 1
    print(f"OK — {hook} passed for: {' '.join(globs)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
