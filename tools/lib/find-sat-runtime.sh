#!/usr/bin/env bash
# Print the satellite runtime archive (the crypto thunks) matching PAIDEIA_AS: it ships beside a release
# compiler or binary cache; a dev-opt compiler has none, so fall back to the release build.
set -euo pipefail
PAIDEIA_AS="${PAIDEIA_AS:-$("$(dirname "${BASH_SOURCE[0]}")/find-paideia-as.sh")}"
a="$(dirname "${PAIDEIA_AS}")/libpaideia_satellite_runtime.a"
[[ -f "${a}" ]] || a="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)/tools/paideia-as/target/release/libpaideia_satellite_runtime.a"
echo "${a}"
