#!/usr/bin/env bash
# Link the user images in build/user (an ELF and a flat .bin per row of IMAGES) from src/user.
set -euo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel)"
PAIDEIA_AS="$("${REPO_ROOT}/tools/lib/find-paideia-as.sh")"
SAT_RUNTIME_A="${SAT_RUNTIME_A:-$(PAIDEIA_AS="${PAIDEIA_AS}" "${REPO_ROOT}/tools/lib/find-sat-runtime.sh")}"
CC_ID="${PAIDEIA_AS_ID:-$(stat -Lc '%n:%s:%Y' "${PAIDEIA_AS}")}"
USER_SRC="${REPO_ROOT}/src/user"
BUILD_DIR="${REPO_ROOT}/build/user"
# Objects live outside the wiped BUILD_DIR, so compile-one.sh can skip unchanged sources.
OBJ_DIR="${REPO_ROOT}/build/user-obj"

# Linked in this order; init follows the images init_userbin_embed.S embeds. A top-level
# <image>.pdx belongs to its image; classify() places every other source.
#   image               link script               also links: object set, .S in tools/build/, or runtime   after link
# An object set is classify()'s, or a row of tools/build/user-sat-sets.tsv (satellite modules).
# runtime: the satellite runtime archive's crypto thunks, with --gc-sections so only the called ones stay.
# gc: --gc-sections alone, so of the kernel-iface set only the constants the image names stay.
IMAGES=(
    "shell                  link.ld                   pds-complete,pds-render,pds-term,ut-term canary=libc,shell strip"
    "child_hello            child_hello.ld            -                      canary=child-hello"
    "true                   true.ld                   -                      -"
    "compositor_selftest    compositor_selftest.ld    -                      -"
    "cat                    cat.ld                    cat-sat,kernel-iface,gc -"
    "ps                     ps.ld                     -                      -"
    "echo_server            echo_server.ld            -                      -"
    "echo_client            echo_client.ld            -                      -"
    "acpi_supervisor        acpi_supervisor.ld        -                      -"
    "pci_enumerator         pci_enumerator.ld         -                      -"
    "audio_supervisor       audio_supervisor.ld       -                      -"
    "elevate_broker_daemon  elevate_broker_daemon.ld  -                      -"
    "keyd                   keyd.ld                   keyd-crypto,kernel-iface,keyd_entropy.S,runtime -"
    "ls                     ls.ld                     libc                   -"
    "pdx_produce            pdx_produce.ld            -                      -"
    "pdx_consume            pdx_consume.ld            -                      -"
    "kprobe                 kprobe.ld                 pds-render             -"
    "init                   init.ld                   init_userbin_embed.S   canary=init"
    "rm                     rm.ld                     -                      -"
    "mv                     mv.ld                     -                      -"
    "cp                     cp.ld                     -                      -"
    "mkdir                  mkdir.ld                  -                      -"
    "touch                  touch.ld                  -                      -"
    "dmesg                  dmesg.ld                  -                      -"
    "run                    run.ld                    -                      -"
    "sh_dispatch            sh_dispatch.ld            -                      -"
    "cspace_probe           cspace_probe.ld           kernel-iface,gc        -"
)
declare -A IS_IMAGE=()
for row in "${IMAGES[@]}"; do
    read -r img ld_script _ <<<"${row}"
    IS_IMAGE[${img}]=1
    [[ -f "${USER_SRC}/${ld_script}" ]] || { echo "[build-user] ${img}: ${ld_script} missing" >&2; exit 1; }
done

# Satellite object sets: set -> its tools/user/<library>/src/<module>.pdx paths, one per line.
declare -A SAT_SRCS=()
while IFS=$'\t' read -r sset lib mods; do
    [[ -z "${sset}" || "${sset}" == \#* ]] && continue
    for m in ${mods//,/ }; do
        f="${REPO_ROOT}/tools/user/${lib}/src/${m}.pdx"
        [[ -f "${f}" ]] || { echo "[build-user] ${sset}: ${f#"${REPO_ROOT}"/} missing" >&2; exit 1; }
        SAT_SRCS[${sset}]+="${f}"$'\n'
    done
done <"${REPO_ROOT}/tools/build/user-sat-sets.tsv"
mapfile -t SAT_FILES < <(printf '%s' ${SAT_SRCS[@]+"${SAT_SRCS[@]}"})

# classify REL: set SETS to the object sets the source src/user/REL joins. First match wins.
classify() {
    case "$1" in
        init/svc_compositor_spawn.pdx|rootfs_seed.pdx|founder_constants.pdx) SETS=(init) ;;
        # The syscall runtime shell and init share; the single-file images inline their syscalls.
        syscall_shim.pdx|errno.pdx|string.pdx) SETS=(shell init) ;;
        libc/*) SETS=(libc) ;;
        elevate_broker/*) SETS=(elevate_broker_daemon) ;;
        rpc_v2/*) SETS=(acpi_supervisor pci_enumerator audio_supervisor) ;;
        aml/*) SETS=(aml) ;;  # archived as libaml.a
        compositor/selftest.pdx|compositor/buffer_age.pdx|compositor/damage_kind.pdx) SETS=(compositor_selftest) ;;
        # Subsystems whose image has not landed compile but link nowhere: shell.elf must stay
        # within EXECVE_IMAGE_MAX.
        a11y/*|compositor/*|color/*|ime/*|input_server/*|libpaideia_ui/*|postui-desktop/*) SETS=() ;;
        *) if [[ -n "${IS_IMAGE[${1%.pdx}]:-}" ]]; then SETS=("${1%.pdx}"); else SETS=(shell); fi ;;
    esac
}

# Skip the whole tier when no input changed since the last complete run. The stamp lives in
# BUILD_DIR, so a partial run (which wiped BUILD_DIR) never leaves a stale one.
USER_STAMP="${BUILD_DIR}/.user-stamp"
stamp_id=""
[[ -f "${USER_STAMP}" ]] && read -r stamp_id <"${USER_STAMP}" || true
# build.sh hands build/user-obj/aml to the gates, so a hand-deleted object must rebuild.
aml_objects_present() {
    local src
    for src in "${USER_SRC}"/aml/*.pdx; do [[ -f "${OBJ_DIR}/aml/$(basename "${src%.pdx}").o" ]] || return 1; done
}
if [[ -z "${NO_INCREMENTAL:-}" && "${stamp_id}" == "${CC_ID}" ]] && aml_objects_present; then
    # Of the gates, only canary.py and its table run here (the canary= steps).
    newer=$(find "${USER_SRC}" ${SAT_FILES[@]+"${SAT_FILES[@]}"} "${PAIDEIA_AS}" "${SAT_RUNTIME_A}" "${REPO_ROOT}"/tools/{lib,build} \
                 "${REPO_ROOT}/tools/gates/canary.py" "${REPO_ROOT}/tools/gates/rules/canaries.tsv" \
                 -newer "${USER_STAMP}" -print -quit 2>/dev/null)
    if [[ -z "${newer}" ]]; then
        echo "[build-user] up to date"
        exit 0
    fi
fi
mkdir -p "${OBJ_DIR}"
USER_START="${OBJ_DIR}/.run-start"
printf '%s\n' "${CC_ID}" >"${USER_START}"

# build.sh stages the satellite *.pdxfs.elf tools here; keep them across the wipe.
SAT_ELF_STASH="$(mktemp -d)"
trap 'rm -rf "${SAT_ELF_STASH}"' EXIT
[[ -d "${BUILD_DIR}" ]] && find "${BUILD_DIR}" -maxdepth 1 -name '*.pdxfs.elf' -exec mv {} "${SAT_ELF_STASH}/" \;
rm -rf "${BUILD_DIR}"
mkdir -p "${BUILD_DIR}"
find "${SAT_ELF_STASH}" -maxdepth 1 -name '*.pdxfs.elf' -exec mv {} "${BUILD_DIR}/" \;

find "${USER_SRC}" -name '*.pdx' -print0 \
  | PAIDEIA_AS="${PAIDEIA_AS}" BUILD_DIR="${OBJ_DIR}" NO_INCREMENTAL="${NO_INCREMENTAL:-}" \
    xargs -0 -P "${PARALLEL_JOBS:-$(nproc)}" -I{} \
        "${REPO_ROOT}/tools/lib/compile-one.sh" "{}" "${USER_SRC}"
if [[ ${#SAT_FILES[@]} -gt 0 ]]; then
    printf '%s\0' "${SAT_FILES[@]}" \
      | PAIDEIA_AS="${PAIDEIA_AS}" BUILD_DIR="${OBJ_DIR}/sat" NO_INCREMENTAL="${NO_INCREMENTAL:-}" \
        xargs -0 -P "${PARALLEL_JOBS:-$(nproc)}" -I{} \
            "${REPO_ROOT}/tools/lib/compile-one.sh" "{}" "${REPO_ROOT}/tools/user"
fi

# Object sets, newline-separated, each in sorted source order.
declare -A OBJS=()
while IFS= read -r -d '' pdx; do
    rel="${pdx#"${USER_SRC}"/}"
    classify "${rel}"
    for s in "${SETS[@]}"; do OBJS[${s}]+="${OBJ_DIR}/${rel%.pdx}.o"$'\n'; done
done < <(find "${USER_SRC}" -name '*.pdx' -print0 | sort -z)
for sset in "${!SAT_SRCS[@]}"; do
    while IFS= read -r f; do
        rel="${f#"${REPO_ROOT}"/tools/user/}"
        OBJS[${sset}]+="${OBJ_DIR}/sat/${rel%.pdx}.o"$'\n'
    done <<<"${SAT_SRCS[${sset}]%$'\n'}"
done
objs_of() { printf '%s' "${OBJS[$1]:-}"; }

# link_image IMAGE LINK-SCRIPT ALSO AFTER: one row of IMAGES.
link_image() {
    local img="$1" ld_script="${USER_SRC}/$2" also="$3" after="$4" elf="${BUILD_DIR}/$1.elf" objs=() x
    local ld_gc=() archives=()
    mapfile -t objs < <(objs_of "${img}")
    for x in ${also//,/ }; do
        case "${x}" in
            -) ;;
            runtime) ld_gc=(--gc-sections); archives=("${SAT_RUNTIME_A}") ;;
            gc) ld_gc=(--gc-sections) ;;
            *.S) # Run from the repository root: its .incbin paths are relative to it.
                 ( cd "${REPO_ROOT}" && as --64 --noexecstack -o "${BUILD_DIR}/${x%.S}.o" "tools/build/${x}" )
                 objs+=("${BUILD_DIR}/${x%.S}.o") ;;
            *) mapfile -t -O "${#objs[@]}" objs < <(objs_of "${x}") ;;
        esac
    done
    [[ ${#objs[@]} -gt 0 ]] || { echo "[build-user] ${img}: no objects" >&2; exit 1; }
    echo "[link-user] ${img}.elf"
    ld -nostdlib --warn-common --fatal-warnings ${ld_gc[@]+"${ld_gc[@]}"} -T "${ld_script}" -o "${elf}" \
        "${objs[@]}" ${archives[@]+"${archives[@]}"}
    objcopy -O binary "${elf}" "${BUILD_DIR}/${img}.bin"
    for x in ${after}; do
        case "${x}" in
            -) ;;
            # shellcheck disable=SC2086
            canary=*) x="${x#canary=}"; python3 -I "${REPO_ROOT}/tools/gates/canary.py" ${x//,/ } ;;
            # After the canaries read the symbols: execve copies the whole file into a buffer capped
            # at EXECVE_IMAGE_MAX, and userbin_embed.S embeds it whole. The loader finds the sidecar by symbol.
            strip) objcopy --strip-all --keep-symbol=_init_caps --keep-symbol=_init_caps_count "${elf}" ;;
            *) echo "[build-user] ${img}: unknown step ${x}" >&2; exit 1 ;;
        esac
    done
}
for row in "${IMAGES[@]}"; do
    read -r img ld_script also after <<<"${row}"
    link_image "${img}" "${ld_script}" "${also}" "${after}"
done

# /bin/legacy-sh, sh_dispatch's fallback, is the stripped shell.
ln -f "${BUILD_DIR}/shell.elf" "${BUILD_DIR}/legacy-sh.elf"

# Archive the AML modules (R30.M1-001..005, #1049-#1053).
#
# An archive rather than a linked ELF because there is no entry point:
# this is the parser library the acpi_supervisor process will link against
# when the userspace ACPI bubble lands. Publishing it as libaml.a now means
# the modules are built and their cross-module symbol graph is resolved on
# every push, so a signature drift between the lexer, the arena and the
# parser is caught here rather than in R30.M2.
#
# tools/gates/verify-aml.sh runs the AML harnesses against these same objects.
mapfile -t aml < <(objs_of aml)
if [[ ${#aml[@]} -gt 0 ]]; then
    rm -f "${BUILD_DIR}/libaml.a"
    ar rcs "${BUILD_DIR}/libaml.a" "${aml[@]}"
    echo "[archive-user] libaml.a"
fi

# Inputs older than this run's start are covered by this build.
mv "${USER_START}" "${USER_STAMP}"
