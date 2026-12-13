#!/usr/bin/env bash
# Call-clobber gate over kernel + user + witness sources (see the .py).
set -uo pipefail
REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
exec python3 -I "${REPO_ROOT}/tools/verify-call-clobber.py" "${REPO_ROOT}/src" "${REPO_ROOT}/tests/kernel"
