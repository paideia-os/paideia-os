#!/usr/bin/env bash
# AML interpreter behaviour. The parser and evaluator are pure computation over a byte buffer, so the
# paideia-as objects libaml.a archives link into native harnesses and run here: the fixture corpus
# (each fixture abuts a guard page), then the fuzz corpus replayed exactly, the cost budget and a
# fixed-seed soak on a scratch copy, which keeps the mutators themselves under test.
# The objects' static properties (confinement, port I/O, signatures) are rows in tools/gates/rules/.
#
# Usage: verify-aml.sh                                     the gate
#        verify-aml.sh --soak [ITERS [SEED [ALARM_SECS]]]  long soak; promotes finds into the corpus
set -uo pipefail
REPO_ROOT="$(git rev-parse --show-toplevel)"
SRC="${REPO_ROOT}/src/user/aml"
OBJ="${REPO_ROOT}/build/user-obj"  # tools/build/build-user.sh's object tree: the gate tests what ships
OUT="${REPO_ROOT}/build/aml"
CORPUS="${REPO_ROOT}/tests/fuzz/aml/corpus"
fail() { echo "[aml] FAIL - $*" >&2; exit 1; }

PAIDEIA_AS="$(bash "${REPO_ROOT}/tools/lib/find-paideia-as.sh")" || fail "cannot locate paideia-as"
CC_BIN="${CC:-cc}"
command -v "${CC_BIN}" >/dev/null || fail "no host C compiler '${CC_BIN}' (the build needs one; L1 links with gcc too)"
export PAIDEIA_AS BUILD_DIR="${OBJ}" PAIDEIA_AS_ID="${PAIDEIA_AS_ID:-$(stat -Lc '%n:%s:%Y' "${PAIDEIA_AS}")}"

shopt -s nullglob
SRCS=("${SRC}"/*.pdx)
(( ${#SRCS[@]} )) || fail "no modules under ${SRC#"${REPO_ROOT}"/}"
# Recompiles only what changed, so a mutant object left by an edited-then-restored source cannot linger.
printf '%s\0' "${SRCS[@]}" | xargs -0 -P "$(nproc)" -I{} "${REPO_ROOT}/tools/lib/compile-one.sh" {} "${REPO_ROOT}/src/user" \
    || fail "an AML module did not compile"
OBJS=()
for s in "${SRCS[@]}"; do OBJS+=("${OBJ}/aml/$(basename "${s%.pdx}").o"); done

mkdir -p "${OUT}"
link() {  # link NAME C_SOURCE: relink when the source, an object, the object set or this script changed
    local bin="${OUT}/$1" key="${CC_BIN} ${OBJS[*]}"
    [[ -f "$2" ]] || fail "missing ${2#"${REPO_ROOT}"/}"
    if [[ -x "${bin}" && "$(cat "${bin}.key" 2>/dev/null)" == "${key}" \
          && -z "$(find "$2" "${OBJS[@]}" "${BASH_SOURCE[0]}" -newer "${bin}" -print -quit)" ]]; then
        return
    fi
    "${CC_BIN}" -std=c11 -O1 -Wall -Wextra -no-pie -z noexecstack -o "${bin}.new" "$2" "${OBJS[@]}" >"${bin}.log" 2>&1 \
        || { sed 's/^/    /' "${bin}.log" >&2; fail "$1 did not link"; }
    mv "${bin}.new" "${bin}" && printf '%s\n' "${key}" >"${bin}.key"
}
link aml_harness "${REPO_ROOT}/tests/user/aml/aml_harness.c"
link aml_fuzz "${REPO_ROOT}/tests/fuzz/aml/aml_fuzz.c"

if [[ "${1:-}" == --soak ]]; then
    exec "${OUT}/aml_fuzz" soak "${CORPUS}" "${2:-100000}" "${3:-1}" "${4:-86400}"
fi

"${OUT}/aml_harness" || fail "the parser/evaluator corpus (tests/user/aml/aml_harness.c)"
"${OUT}/aml_fuzz" replay "${CORPUS}" || fail "a corpus entry no longer reproduces its recorded outcome"
"${OUT}/aml_fuzz" budget >/dev/null || fail "a baseline fixture exceeded its cost budget"
# The soak may promote finds; a scratch copy keeps the tree clean and the verdict independent of earlier runs.
SCRATCH="${OUT}/soak-corpus"
rm -rf "${SCRATCH}" && mkdir -p "${SCRATCH}" && cp "${CORPUS}"/* "${SCRATCH}/"
"${OUT}/aml_fuzz" soak "${SCRATCH}" 4000 20260816 300 \
    || fail "the fixed-seed soak tripped an invariant; the input is in ${SCRATCH#"${REPO_ROOT}"/}"
echo "[aml] PASS"
