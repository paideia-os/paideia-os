#!/usr/bin/env python3
"""Design docs say what became of them: landed, superseded, partial or open with an issue.

Fails when a design/ doc's status line calls it a draft, planned or proposed, and when the pushed range
adds one with no status line in its first HEAD lines. Audit records and retrospectives are history and exempt.

Usage: verify-doc-status.py [base] [head]   (default origin/main HEAD)
"""
import pathlib
import re
import subprocess
import sys

HEAD = 12
EXEMPT = ("design/audit/", "design/round-retrospectives/")
STATUS = re.compile(r"^\s*(?:[>*-]\s*)?\**status\b\**\s*:?\**\s*:?\s*\**\s*(.*)", re.I)
UNRESOLVED = re.compile(r"(draft|planned|proposed|proposal)\b", re.I)


def unresolved(text):
    """The first status line that leaves the doc's fate open, wherever it stands before the first 40 lines end."""
    for n, line in enumerate(text.splitlines()[:40], 1):
        m = STATUS.match(line)
        if m and UNRESOLVED.match(m.group(1)):
            return n, line.strip()
    return None


def has_status(text):
    return any(STATUS.match(l) and STATUS.match(l).group(1) for l in text.splitlines()[:HEAD])


def self_test():
    bad = ("# T\n\n**Status:** Draft v0.1", "# T\n**Status**: proposal (x)", "Status: **Planned**", "\n" * 32 + "**Status:** Draft")
    good = ("**Status:** Open — #1", "**Status:** Landed — draft.pdx", "The status of a draft is open", "| Status | Draft |")
    assert all(unresolved(t) for t in bad) and not any(unresolved(t) for t in good), "unresolved() self-test"
    assert has_status(good[0]) and not has_status("# T\n\ntext") and not has_status("\n" * HEAD + good[0]), "has_status() self-test"


def main(argv):
    self_test()
    base, head = (argv + ["origin/main", "HEAD"][len(argv):])[:2]
    root = pathlib.Path(subprocess.run(["git", "rev-parse", "--show-toplevel"], capture_output=True, text=True, check=True).stdout.strip())
    hits, docs = [], sorted((root / "design").rglob("*.md"))
    for p in docs:
        rel = p.relative_to(root).as_posix()
        found = None if rel.startswith(EXEMPT) else unresolved(p.read_text(errors="replace"))
        if found:
            hits.append(f"{rel}:{found[0]}: unresolved status: {found[1][:90]}")
    added = subprocess.run(["git", "diff", "--name-only", "--diff-filter=A", f"{base}...{head}", "--", "design/*.md"],
                           cwd=root, capture_output=True, text=True, check=True).stdout.split()
    for rel in added:
        text = subprocess.run(["git", "show", f"{head}:{rel}"], cwd=root, capture_output=True, text=True, check=True).stdout
        if not rel.startswith(EXEMPT) and not has_status(text):
            hits.append(f"{rel}: new doc without a status line in its first {HEAD} lines")
    for h in hits:
        print(h)
    if hits:
        print(f"[doc-status] {len(hits)} doc(s). Write `**Status:** Landed — <code>`, `Superseded by <path>`, "
              "`Partial — landed: …; open: #N` or `Open — #N`.", file=sys.stderr)
        return 1
    print(f"[doc-status] OK: {len(docs)} design docs, {len(added)} new")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
