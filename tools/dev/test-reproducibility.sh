#!/usr/bin/env bash
# Checks that builds are reproducible: build/kernel.elf and the boot images (mkimage.sh esp and build,
# mkfs-pdxb.sh) must be byte-identical across runs. Developer aid, run by hand.
#   (default)      three clean builds, each followed by the images; deletes build/ each time.
#   --images-only  builds the images twice from build/ as it stands; writes only to a scratch directory.
# Exit: 0 identical, 1 some artifact differs, 2 a build failed.
set -uo pipefail
REPO_ROOT="$(git rev-parse --show-toplevel)"
cd "$REPO_ROOT"
# The object store is off so each clean build really compiles instead of reusing cached objects.
export PAIDEIA_CAS=off

IMAGES_ONLY=0
case "${1:-}" in
    --images-only) IMAGES_ONLY=1 ;;
    "") ;;
    *) echo "usage: tools/dev/test-reproducibility.sh [--images-only]" >&2; exit 2 ;;
esac
RUNS=$(( IMAGES_ONLY ? 2 : 3 ))
SCRATCH="$(mktemp -d -t paideia-repro.XXXXXX)"
trap 'rm -rf "$SCRATCH"' EXIT

# images DIR: every boot image, built from build/ without touching it.
images() {
    bash tools/image/mkimage.sh esp --skip-builds --out-dir="$1" \
        && bash tools/image/mkimage.sh build --no-firmware --skip-builds --out-dir="$1" \
        && PDXB_IMAGE_SIZE_MIB=8 bash tools/image/mkfs-pdxb.sh "$1/pdxb.img"
}

for i in $(seq 1 "$RUNS"); do
    # A clock leak shows only when the runs straddle a second boundary.
    (( i > 1 )) && sleep 1
    if (( ! IMAGES_ONLY )); then
        echo "[repro] clean build $i/$RUNS..."
        rm -rf build
        if ! ./tools/build.sh >"$SCRATCH/build-$i.log" 2>&1; then
            tail -n 30 "$SCRATCH/build-$i.log"
            echo "[repro] FAIL — build $i itself failed"
            exit 2
        fi
    fi
    echo "[repro] images $i/$RUNS..."
    if ! images "$SCRATCH/run$i" >"$SCRATCH/images-$i.log" 2>&1; then
        tail -n 30 "$SCRATCH/images-$i.log"
        echo "[repro] FAIL — image build $i failed"
        exit 2
    fi
    { (( IMAGES_ONLY )) || sha256sum build/kernel.elf build/kernel-product.elf; (cd "$SCRATCH/run$i" && sha256sum -- *); } >"$SCRATCH/hashes-$i"
done

FAIL=0
for i in $(seq 2 "$RUNS"); do
    if ! diff -u --label "run 1" --label "run $i" "$SCRATCH/hashes-1" "$SCRATCH/hashes-$i"; then
        FAIL=1
    fi
done
if (( FAIL )); then
    echo "REPRODUCIBILITY FAIL — artifacts differ across $RUNS runs"
    exit 1
fi
cat "$SCRATCH/hashes-1"
echo "REPRODUCIBILITY OK ($RUNS runs)"
