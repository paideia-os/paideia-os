#!/usr/bin/env bash
# ECOSYSTEM_STATUS.md on stdout, from the tree alone (gate row [ecosystem-status]).
exec python3 -I "$(git rev-parse --show-toplevel)/tools/dev/gen_status.py" ecosystem
