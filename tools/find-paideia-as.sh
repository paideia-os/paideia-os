#!/usr/bin/env bash
# Locate the paideia-as binary the PaideiaOS build uses.
# Resolves to tools/paideia-as/target/{release,dev-opt}/paideia-as, whichever is newer.
# Verifies version >= 0.43.0 (strict symbol binding by default).

set -euo pipefail

# PAIDEIA_AS_BIN pins a specific binary (e.g. a verified copy while the compiler is being changed).
if [[ -n "${PAIDEIA_AS_BIN:-}" ]]; then
    [[ -x "${PAIDEIA_AS_BIN}" ]] || { echo "PAIDEIA_AS_BIN is not executable: ${PAIDEIA_AS_BIN}" >&2; exit 1; }
    echo "${PAIDEIA_AS_BIN}"
    exit 0
fi

REPO_ROOT="$(git rev-parse --show-toplevel)"
SUBMODULE_BIN="${REPO_ROOT}/tools/paideia-as/target/release/paideia-as"
# The dev-opt profile (fast compiler iteration) wins when it is the newer build.
DEV_OPT_BIN="${REPO_ROOT}/tools/paideia-as/target/dev-opt/paideia-as"
if [[ -f "${DEV_OPT_BIN}" && ( ! -f "${SUBMODULE_BIN}" || "${DEV_OPT_BIN}" -nt "${SUBMODULE_BIN}" ) ]]; then
    SUBMODULE_BIN="${DEV_OPT_BIN}"
fi
MIN_VERSION="0.43.0"

if [[ ! -d "${REPO_ROOT}/tools/paideia-as/.git" && ! -f "${REPO_ROOT}/tools/paideia-as/.git" ]]; then
    echo "paideia-as submodule not initialised" >&2
    echo "  run: git submodule update --init --recursive" >&2
    exit 1
fi

# Binaries are cached per submodule commit (clean compiler inputs only), so a fresh worktree or a
# checkout of an already-built commit needs no cargo build. The runtime archive host-test links travels along.
PAS_DIR="${REPO_ROOT}/tools/paideia-as"
BIN_CACHE="${PAIDEIA_BIN_CACHE:-${HOME}/.cache/paideia/bin}"
COMMIT="$(git -C "${PAS_DIR}" rev-parse HEAD 2>/dev/null || true)"
CLEAN=0
[[ -n "${COMMIT}" && -z "$(git -C "${PAS_DIR}" status --porcelain -- crates Cargo.toml Cargo.lock 2>/dev/null)" ]] && CLEAN=1
CACHED="${BIN_CACHE}/${COMMIT}/paideia-as"

# Prints why the local binary cannot be used; silent when it can.
local_problem() {
    [[ -f "${SUBMODULE_BIN}" ]] || { echo "paideia-as binary not built at ${SUBMODULE_BIN}"; return; }
    local version lowest head_time bin_time
    version=$("${SUBMODULE_BIN}" --version 2>/dev/null | awk '{print $NF}' || echo "unknown")
    [[ "${version}" != "unknown" ]] || { echo "paideia-as binary at ${SUBMODULE_BIN} exists but --version failed"; return; }
    lowest=$(printf '%s\n' "${MIN_VERSION}" "${version}" | sort -V | head -1)
    [[ "${lowest}" == "${MIN_VERSION}" ]] || { echo "paideia-as ${version} < ${MIN_VERSION}; rebuild submodule against a newer commit"; return; }
    # Freshness: the binary must postdate the newest commit touching compiler inputs (PA8-m1-002c #903);
    # docs- and test-only commits leave it current.
    head_time=$(git -C "${PAS_DIR}" log -1 --format=%ct HEAD -- crates ':(exclude,glob)crates/*/tests/**' Cargo.toml Cargo.lock 2>/dev/null || echo "0")
    bin_time=$(stat -c %Y "${SUBMODULE_BIN}" 2>/dev/null || echo "0")
    [[ "${bin_time}" -ge "${head_time}" ]] || echo "paideia-as binary is older than submodule HEAD; rebuild required"
}

problem="$(local_problem)"
if [[ -z "${problem}" ]]; then
    if [[ ${CLEAN} -eq 1 && ! -x "${CACHED}" ]]; then
        tmp="${BIN_CACHE}/.${COMMIT}.$$"
        mkdir -p "${tmp}" && cp "${SUBMODULE_BIN}" "${tmp}/paideia-as" \
            && { cp "${PAS_DIR}/target/release/libpaideia_satellite_runtime.a" "${tmp}/" 2>/dev/null || true; } \
            && mv -T "${tmp}" "${BIN_CACHE}/${COMMIT}" 2>/dev/null || rm -rf "${tmp}"
    fi
    echo "${SUBMODULE_BIN}"
elif [[ ${CLEAN} -eq 1 && -x "${CACHED}" ]]; then
    echo "${CACHED}"
else
    echo "${problem}" >&2
    echo "  run: (cd ${PAS_DIR} && cargo build --profile dev-opt -p paideia-as)" >&2
    exit 1
fi
