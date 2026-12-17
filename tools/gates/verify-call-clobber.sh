#!/usr/bin/env bash
# Call-clobber gate over kernel + user + witness sources (see the .py).
set -uo pipefail
REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
mkdir -p "${REPO_ROOT}/build"
exec python3 -I "${REPO_ROOT}/tools/gates/verify-call-clobber.py" --cache "${REPO_ROOT}/build/.call-clobber.pickle" "${REPO_ROOT}/src" "${REPO_ROOT}/tests/kernel"
