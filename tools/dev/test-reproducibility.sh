#!/usr/bin/env bash
# Checks that the kernel build is reproducible: three clean builds must give a byte-identical
# build/kernel.elf. Developer aid, run by hand; it deletes build/ three times.
# The object store is off so each build really compiles instead of reusing cached objects.
set -uo pipefail
REPO_ROOT="$(git rev-parse --show-toplevel)"
cd "$REPO_ROOT"
export PAIDEIA_CAS=off

HASHES=()
for i in 1 2 3; do
    echo "[repro] clean build $i/3..."
    rm -rf build
    if ! ./tools/build.sh >/dev/null 2>&1; then
        echo "[repro] FAIL — build $i itself failed"
        exit 2
    fi
    if [[ ! -f build/kernel.elf ]]; then
        echo "[repro] FAIL — build/kernel.elf missing after build $i"
        exit 2
    fi
    H=$(sha256sum build/kernel.elf | awk '{print $1}')
    HASHES+=("$H")
    echo "[repro] build $i sha256: $H"
done

# Assert all three hashes match
FIRST="${HASHES[0]}"
FAIL=0
for i in 1 2; do
    if [[ "${HASHES[$i]}" != "$FIRST" ]]; then
        FAIL=1
        break
    fi
done

if [[ $FAIL -eq 0 ]]; then
    echo "REPRODUCIBILITY OK ($FIRST)"
    exit 0
else
    echo "REPRODUCIBILITY FAIL — three-way hash mismatch:"
    printf '  build 1: %s\n' "${HASHES[0]}"
    printf '  build 2: %s\n' "${HASHES[1]}"
    printf '  build 3: %s\n' "${HASHES[2]}"
    exit 1
fi
