#!/usr/bin/env bash
# One-time clone setup: activate the push gate (.githooks/pre-push).
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
git config core.hooksPath .githooks
echo "core.hooksPath = .githooks (push gate active)"
