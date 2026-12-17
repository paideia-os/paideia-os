#!/usr/bin/env python3
"""Prose budget on added .pdx lines (CLAUDE.md "Write less prose").

Scope: src/ and tests/. Fails when a change adds a `justification:` string over JUST_MAX chars or a
run of more than RUN_MAX consecutive `//` comment lines. Existing text is not
judged. A line containing `prose-ok` is exempt.

Usage: verify-prose-budget.py [base] [head]   (default origin/main HEAD)
"""
import re
import subprocess
import sys

JUST_MAX = 300
RUN_MAX = 12
JUST = re.compile(r'justification:\s*"((?:[^"\\]|\\.)*)"')


def main(argv):
    base = argv[0] if argv else "origin/main"
    head = argv[1] if len(argv) > 1 else "HEAD"
    diff = subprocess.run(
        ["git", "diff", "-U0", "--no-color", f"{base}...{head}", "--", "src/*.pdx", "tests/*.pdx"],
        capture_output=True, text=True, check=True).stdout
    hits, path, ln, run, run_start = [], None, 0, 0, 0

    def end_run():
        if run > RUN_MAX:
            hits.append(f"{path}:{run_start}: {run} consecutive comment lines added (max {RUN_MAX})")

    for line in diff.splitlines():
        if line.startswith("+++ "):
            end_run(); run = 0
            path = line[6:] if line.startswith("+++ b/") else None
        elif line.startswith("@@"):
            end_run(); run = 0
            ln = int(re.search(r"\+(\d+)", line).group(1))
        elif line.startswith("+") and path:
            text = line[1:]
            if "prose-ok" not in text:
                for m in JUST.finditer(text):
                    if len(m.group(1)) > JUST_MAX:
                        hits.append(f"{path}:{ln}: justification is {len(m.group(1))} chars (max {JUST_MAX})")
            if text.strip().startswith("//") and "prose-ok" not in text:
                if run == 0:
                    run_start = ln
                run += 1
            else:
                end_run(); run = 0
            ln += 1
    end_run()
    for h in hits:
        print(h)
    if hits:
        print(f"[prose-budget] {len(hits)} over budget. State intent in 1-3 lines; refer to "
              "facts by name (CLAUDE.md). Mark a reviewed exception with `prose-ok`.",
              file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
