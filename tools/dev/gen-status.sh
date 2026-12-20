#!/usr/bin/env bash
# STATUS.md on stdout, from the tree alone (gate row [status] in tools/gates/rules/generated.tsv).
exec python3 -I "$(git rev-parse --show-toplevel)/tools/dev/gen_status.py" status
