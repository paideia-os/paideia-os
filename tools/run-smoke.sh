#!/usr/bin/env bash
# Boot one QEMU smoke mode from tools/smoke/modes.tsv and check its serial log against the
# mode's goldens. Run by .githooks/pre-push and by hand; modes.tsv documents columns and profiles.
#
# Usage: tools/run-smoke.sh [--with-disk] [--wipe] MODE
#        tools/run-smoke.sh --print-cmd MODE | --list | --lint [--self-test]
#   --with-disk  add the pdxb and q35 profiles (persistent PDXB image at DISK_IMAGE_PATH)
#   --wipe       re-mkfs the PDXB image before booting
#   --print-cmd  print build, setup, timeout, checks and the QEMU command; run nothing
#   --lint       validate modes.tsv, blocked.tsv and absent.tsv; --self-test also proves each rule rejects a planted row
#
# A mode listed in tools/smoke/blocked.tsv waits on an open issue: it exits 77 without booting
# unless SMOKE_RUN_BLOCKED=1. Text tools/smoke/absent.tsv forbids for a mode fails it wherever it occurs in the log.
# Environment: SMOKE_SKIP_BUILD=1 (caller built), SMOKE_FULL_TIMEOUT=1 (no early stop),
#   SMOKE_TIMEOUT_SCALE (1), SMOKE_MEM_MB (256), SMOKE_LOG_DIR (build/smoke), DISK_IMAGE_PATH,
#   PDXB_IMAGE_SIZE_MIB (128), RELEASE_LINE_BUDGET (40), SMOKE_INJECT_EARLY=1 (uart/shell: inject at
#   boot as typeahead); QEMU knobs are listed in tools/smoke/qemu.sh.
# Exit: 0 pass, 1 fail, 2 usage, mode-table or build error, 77 skipped (blocked, or QEMU, firmware or helper missing).

set -uo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel)"
MODES_TSV="${REPO_ROOT}/tools/smoke/modes.tsv"
BLOCKED_TSV="${REPO_ROOT}/tools/smoke/blocked.tsv"
ABSENT_TSV="${REPO_ROOT}/tools/smoke/absent.tsv"
# shellcheck source=smoke/qemu.sh
source "${REPO_ROOT}/tools/smoke/qemu.sh"

KNOWN_PROFILES=",smp,smp8,cpu-max,dev,net,nic-e1000e,nic-rtl8139,net-silent,responder,netconsole,vga-std,vga-virtio,usb-kbd,usb-storage,nvme-blank,ahci-blank,intel-hda,tpm-crb,pdxb,pdxb-fresh,pdxb-enc,uart,shell,paced,ps2-type,no-i8042,product,release,uefi,iommu,x2apic,seq,exits,q35,"

usage() { sed -n '2,/^$/s/^# \{0,1\}//p' "$0"; }

# The kernel's netconsole target port: _netcon_dst_port in src/kernel/core/net/netcon.pdx.
NETCON_PORT=6666

# Prints MODE's row from TABLE (default modes.tsv).
mode_row() { awk -F'\t' -v m="$1" '!/^#/ && $1 == m' "${2:-${MODES_TSV}}"; }

# Prints the keys that type TEXT (printf %b); fails on a character no key types.
keys_of() { printf '%b' "$1" | python3 -I "${REPO_ROOT}/tools/smoke/ps2-type.py" --check; }

# Prints "issue<TAB>reason" when blocked.tsv blocks MODE.
blocked_row() { awk -F'\t' -v m="$1" '!/^#/ && $1 == m {print $2 "\t" $3}' "${BLOCKED_TSV}"; }

# Prints the texts absent.tsv forbids in MODE's log, one per line.
absent_texts() { awk -F'\t' -v m="$1" '!/^#/ && $1 == m {print $2}' "${ABSENT_TSV}"; }

# lint_table FILE: one message per broken row on stderr; returns 1 if any.
lint_table() {
    local file="$1" bad=0 n=0 line mode profile timeout check inject hold p f
    local -A seen=()
    local -a seq_rows=()
    while IFS= read -r line || [[ -n "${line}" ]]; do
        n=$((n + 1))
        [[ -z "${line}" || "${line}" == \#* ]] && continue
        if [[ "$(awk -F'\t' '{print NF}' <<< "${line}")" -ne 6 ]] || [[ "${line}" == *$'\t\t'* ]]; then
            echo "modes.tsv:${n}: want six non-empty tab-separated columns" >&2; bad=1; continue
        fi
        IFS=$'\t' read -r mode profile timeout check inject hold <<< "${line}"
        [[ "${mode}" =~ ^[a-z0-9_]+$ ]] || { echo "modes.tsv:${n}: bad mode name '${mode}'" >&2; bad=1; }
        [[ -z "${seen[${mode}]:-}" ]] || { echo "modes.tsv:${n}: duplicate mode ${mode}" >&2; bad=1; }
        seen[${mode}]=1
        [[ "${profile}" == "-" ]] && profile=""
        for p in ${profile//,/ }; do
            [[ "${KNOWN_PROFILES}" == *",${p},"* ]] || { echo "modes.tsv:${n}: unknown profile '${p}'" >&2; bad=1; }
        done
        if qemu_has "${profile}" vga-std && qemu_has "${profile}" vga-virtio; then
            echo "modes.tsv:${n}: vga-std and vga-virtio conflict" >&2; bad=1
        fi
        if qemu_has "${profile}" nic-e1000e && qemu_has "${profile}" nic-rtl8139; then
            echo "modes.tsv:${n}: nic-e1000e and nic-rtl8139 conflict" >&2; bad=1
        fi
        if [[ ",${profile}" == *,nic-* ]] && ! qemu_has "${profile}" net && ! qemu_has "${profile}" dev; then
            echo "modes.tsv:${n}: nic-* picks the NIC of the net or dev profile; add one" >&2; bad=1
        fi
        if qemu_has "${profile}" net-silent && { qemu_has "${profile}" responder || { ! qemu_has "${profile}" net && ! qemu_has "${profile}" dev; }; }; then
            echo "modes.tsv:${n}: net-silent replaces the network of the net or dev profile, which a responder needs" >&2; bad=1
        fi
        if qemu_has "${profile}" netconsole && { ! qemu_has "${profile}" nic-e1000e || qemu_has "${profile}" net-silent; }; then
            echo "modes.tsv:${n}: netconsole needs nic-e1000e (the only NIC the kernel sends it on) and a network that delivers" >&2; bad=1
        fi
        f=0
        for p in nvme-blank pdxb pdxb-fresh pdxb-enc; do qemu_has "${profile}" "${p}" && f=$((f + 1)); done
        (( f <= 1 )) || { echo "modes.tsv:${n}: nvme-blank, pdxb, pdxb-fresh and pdxb-enc each claim nvme0; pick one" >&2; bad=1; }
        if (( f )) && ! qemu_has "${profile}" q35 && ! qemu_has "${profile}" uefi; then
            echo "modes.tsv:${n}: an NVMe disk needs q35 or uefi (the disk modes are pinned to the q35 topology)" >&2; bad=1
        fi
        if qemu_has "${profile}" ahci-blank && ! qemu_has "${profile}" q35 && ! qemu_has "${profile}" uefi; then
            echo "modes.tsv:${n}: ahci-blank's disk goes on q35's own AHCI; add q35 or uefi" >&2; bad=1
        fi
        if qemu_has "${profile}" q35 && qemu_has "${profile}" uefi; then
            echo "modes.tsv:${n}: uefi already boots q35; drop q35" >&2; bad=1
        fi
        if (qemu_has "${profile}" iommu || qemu_has "${profile}" x2apic) && ! qemu_has "${profile}" uefi; then
            echo "modes.tsv:${n}: iommu and x2apic need uefi: only that boot reads the DMAR" >&2; bad=1
        fi
        if qemu_has "${profile}" x2apic && (qemu_has "${profile}" cpu-max || qemu_has "${profile}" dev); then
            echo "modes.tsv:${n}: x2apic picks -cpu host; drop cpu-max and dev" >&2; bad=1
        fi
        if qemu_has "${profile}" release && qemu_has "${profile}" uefi; then
            echo "modes.tsv:${n}: release budgets every line of the log, and under uefi the firmware and the stub print first" >&2; bad=1
        fi
        if qemu_has "${profile}" seq; then
            [[ "${profile}" == seq && "${timeout}${inject}${hold}" == "---" ]] \
                || { echo "modes.tsv:${n}: a seq row takes only child modes" >&2; bad=1; }
            seq_rows+=("${n} ${check}")
            continue
        fi
        [[ "${timeout}" =~ ^[1-9][0-9]*$ ]] || { echo "modes.tsv:${n}: timeout '${timeout}' is not a positive integer" >&2; bad=1; }
        for f in ${check}; do
            [[ -f "${REPO_ROOT}/tests/${f}" ]] || { echo "modes.tsv:${n}: golden tests/${f} not found" >&2; bad=1; }
        done
        if qemu_has "${profile}" uart || qemu_has "${profile}" shell; then
            [[ "${inject}" != "-" ]] || { echo "modes.tsv:${n}: uart/shell row needs inject" >&2; bad=1; }
            [[ "${inject}" != @* || -f "${REPO_ROOT}/tests/${inject#@}" ]] \
                || { echo "modes.tsv:${n}: inject file tests/${inject#@} not found" >&2; bad=1; }
            [[ "${hold}" =~ ^[0-9]+$ ]] || { echo "modes.tsv:${n}: uart/shell row needs an integer hold" >&2; bad=1; }
            qemu_has "${profile}" ps2-type && { echo "modes.tsv:${n}: ps2-type proves the keyboard alone; drop uart/shell" >&2; bad=1; }
        elif qemu_has "${profile}" ps2-type; then
            [[ "${hold}" == "-" ]] || { echo "modes.tsv:${n}: ps2-type has no pipe to hold open" >&2; bad=1; }
            qemu_has "${profile}" no-i8042 && ! qemu_has "${profile}" usb-kbd \
                && { echo "modes.tsv:${n}: ps2-type needs a keyboard: the i8042 that no-i8042 removes, or usb-kbd" >&2; bad=1; }
            if [[ "${inject}" == "-" ]]; then
                echo "modes.tsv:${n}: ps2-type row needs inject" >&2; bad=1
            elif ! keys_of "${inject}" >/dev/null; then
                echo "modes.tsv:${n}: inject has a character no key types" >&2; bad=1
            fi
        elif [[ "${inject}${hold}" != "--" ]]; then
            echo "modes.tsv:${n}: inject and hold need the uart, shell or ps2-type profile" >&2; bad=1
        fi
    done < "${file}"
    for line in "${seq_rows[@]}"; do
        for f in ${line#* }; do
            [[ -n "${seen[${f}]:-}" ]] || { echo "modes.tsv:${line%% *}: seq child ${f} is not a mode" >&2; bad=1; }
        done
    done
    return "${bad}"
}

# lint_blocked FILE [MODES]: each row blocks one non-seq mode of MODES on its open issues.
lint_blocked() {
    local file="$1" modes="${2:-${MODES_TSV}}" bad=0 n=0 line mode issue reason row
    local -A seen=()
    while IFS= read -r line || [[ -n "${line}" ]]; do
        n=$((n + 1))
        [[ -z "${line}" || "${line}" == \#* ]] && continue
        if [[ "$(awk -F'\t' '{print NF}' <<< "${line}")" -ne 3 || "${line}" == *$'\t\t'* || "${line}" == *$'\t' ]]; then
            echo "blocked.tsv:${n}: want three non-empty tab-separated columns" >&2; bad=1; continue
        fi
        IFS=$'\t' read -r mode issue reason <<< "${line}"
        row="$(mode_row "${mode}" "${modes}")"
        if [[ -z "${row}" ]]; then
            echo "blocked.tsv:${n}: ${mode} is not a mode" >&2; bad=1
        elif [[ "$(cut -f2 <<< "${row}")" == seq ]]; then
            echo "blocked.tsv:${n}: block the children of seq row ${mode}, not the row" >&2; bad=1
        fi
        [[ "${issue}" =~ ^#[0-9]+(,#[0-9]+)*$ ]] || { echo "blocked.tsv:${n}: issue '${issue}' is not #N[,#N...]" >&2; bad=1; }
        [[ -z "${seen[${mode}]:-}" ]] || { echo "blocked.tsv:${n}: duplicate mode ${mode}" >&2; bad=1; }
        seen[${mode}]=1
    done < "${file}"
    return "${bad}"
}

# lint_absent FILE [MODES]: each row forbids one text in the log of one non-seq mode of MODES that no golden of
# that mode requires.
lint_absent() {
    local file="$1" modes="${2:-${MODES_TSV}}" bad=0 n=0 line mode text row g key
    local -A seen=()
    while IFS= read -r line || [[ -n "${line}" ]]; do
        n=$((n + 1))
        [[ -z "${line}" || "${line}" == \#* ]] && continue
        if [[ "$(awk -F'\t' '{print NF}' <<< "${line}")" -ne 2 || "${line}" == *$'\t' || "${line}" == $'\t'* ]]; then
            echo "absent.tsv:${n}: want two non-empty tab-separated columns" >&2; bad=1; continue
        fi
        IFS=$'\t' read -r mode text <<< "${line}"
        row="$(mode_row "${mode}" "${modes}")"
        if [[ -z "${row}" ]]; then
            echo "absent.tsv:${n}: ${mode} is not a mode" >&2; bad=1
        elif [[ "$(cut -f2 <<< "${row}")" == seq ]]; then
            echo "absent.tsv:${n}: forbid the text in the children of seq row ${mode}, not the row" >&2; bad=1
        else
            for g in $(cut -f4 <<< "${row}"); do
                if grep -Fq -- "${text}" "${REPO_ROOT}/tests/${g}" 2>/dev/null; then
                    echo "absent.tsv:${n}: tests/${g} requires the text this row forbids in ${mode}" >&2; bad=1
                fi
            done
        fi
        key="${mode}"$'\t'"${text}"
        [[ -z "${seen["${key}"]:-}" ]] || { echo "absent.tsv:${n}: duplicate row" >&2; bad=1; }
        seen["${key}"]=1
    done < "${file}"
    return "${bad}"
}

# Each planted row breaks one lint rule; lint must reject every one and accept the real tables.
lint_self_test() {
    local tmp row fails=0 seq_mode
    tmp="$(mktemp)"
    local -a planted=(
        $'boot_x\t-\t5\tr8/no-such-golden.txt\t-\t-'
        $'boot_x\tbogus\t5\tr8/expected-boot-min.txt\t-\t-'
        $'boot_min\t-\t5\tr8/expected-boot-min.txt\t-\t-'
        $'boot_x\t-\tfive\tr8/expected-boot-min.txt\t-\t-'
        $'boot_x\t-\t5\tr8/expected-boot-min.txt\t-'
        $'boot_x\t-\t5\t\tr8/expected-boot-min.txt\t-\t-'
        $'Boot-X\t-\t5\tr8/expected-boot-min.txt\t-\t-'
        $'boot_x\tshell\t5\tr8/expected-boot-min.txt\t-\t3'
        $'boot_x\tshell\t5\tr8/expected-boot-min.txt\techo\\n\tlong'
        $'boot_x\tshell\t5\tr8/expected-boot-min.txt\t@no/such/cmdline.txt\t3'
        $'boot_x\t-\t5\tr8/expected-boot-min.txt\techo\\n\t3'
        $'boot_x\t-\t5\t\t-\t-'
        $'boot_x\t-\t0\tr8/expected-boot-min.txt\t-\t-'
        $'boot_x\t-\t5\tr8/expected-boot-min.txt\t-\t3'
        $'boot_x\tvga-std,vga-virtio\t5\tr8/expected-boot-min.txt\t-\t-'
        $'boot_x\tnet,nic-e1000e,nic-rtl8139\t5\tr8/expected-boot-min.txt\t-\t-'
        $'boot_x\tnic-e1000e\t5\tr8/expected-boot-min.txt\t-\t-'
        $'boot_x\tnet-silent\t5\tr8/expected-boot-min.txt\t-\t-'
        $'boot_x\tnet,net-silent,responder\t5\tr8/expected-boot-min.txt\t-\t-'
        $'boot_x\tnet,netconsole\t5\tr8/expected-boot-min.txt\t-\t-'
        $'boot_x\tnet,nic-e1000e,net-silent,netconsole\t5\tr8/expected-boot-min.txt\t-\t-'
        $'boot_x\tnvme-blank,pdxb\t5\tr8/expected-boot-min.txt\t-\t-'
        $'boot_x\tq35,pdxb-fresh,pdxb-enc\t5\tr8/expected-boot-min.txt\t-\t-'
        $'boot_x\tseq\t-\tboot_min no_such_mode\t-\t-'
        $'boot_x\tseq,smp\t-\tboot_min\t-\t-'
        $'boot_x\tpdxb\t5\tr8/expected-boot-min.txt\t-\t-'
        $'boot_x\tahci-blank\t5\tr8/expected-boot-min.txt\t-\t-'
        $'boot_x\tq35,uefi\t5\tr8/expected-boot-min.txt\t-\t-'
        $'boot_x\tps2-type\t5\tr8/expected-boot-min.txt\t-\t-'
        $'boot_x\tps2-type\t5\tr8/expected-boot-min.txt\techo\\n\t3'
        $'boot_x\tps2-type\t5\tr8/expected-boot-min.txt\techo \\xe9\\n\t-'
        $'boot_x\tps2-type,shell\t5\tr8/expected-boot-min.txt\techo\\n\t3'
        $'boot_x\tps2-type,no-i8042\t5\tr8/expected-boot-min.txt\techo\\n\t-'
        $'boot_x\tiommu\t5\tr8/expected-boot-min.txt\t-\t-'
        $'boot_x\trelease,uefi\t10\trelease/expected-release-boot.txt\t-\t-'
        $'boot_x\tuefi,x2apic,cpu-max\t5\tr8/expected-boot-min.txt\t-\t-'
    )
    seq_mode="$(awk -F'\t' '!/^#/ && $2 == "seq" {print $1; exit}' "${MODES_TSV}")"
    local -a planted_blocked=(
        $'no_such_mode\t#1\treason'
        $'boot_min\t2738\treason'
        $'boot_min\t#1'
        $'boot_min\t#1\t'
        "${seq_mode}"$'\t#1\treason'
        $'boot_min\t#1\treason\nboot_min\t#2\treason'
    )
    local required
    required="$(grep -m1 -v '^[[:space:]]*$' "${REPO_ROOT}/tests/$(mode_row boot_min | cut -f4 | cut -d' ' -f1)")"
    local -a planted_absent=(
        $'no_such_mode\tX'
        'boot_min'
        $'boot_min\t'
        "${seq_mode}"$'\tX'
        $'boot_min\tX\nboot_min\tX'
        "boot_min"$'\t'"${required#\~}"
    )
    if ! lint_table "${MODES_TSV}" || ! lint_blocked "${BLOCKED_TSV}" || ! lint_absent "${ABSENT_TSV}"; then
        echo "lint self-test: FAIL (the real modes.tsv, blocked.tsv or absent.tsv does not lint clean)" >&2; fails=1
    fi
    for row in "${planted[@]}"; do
        { cat "${MODES_TSV}"; printf '%s\n' "${row}"; } > "${tmp}"
        if lint_table "${tmp}" 2>/dev/null; then
            echo "lint self-test: FAIL (accepted planted row: ${row//$'\t'/ | })" >&2; fails=1
        fi
    done
    for row in "${planted_blocked[@]}"; do
        { cat "${BLOCKED_TSV}"; printf '%s\n' "${row}"; } > "${tmp}"
        if lint_blocked "${tmp}" 2>/dev/null; then
            echo "lint self-test: FAIL (accepted planted blocked.tsv row: ${row//$'\t'/ | })" >&2; fails=1
        fi
    done
    for row in "${planted_absent[@]}"; do
        { cat "${ABSENT_TSV}"; printf '%s\n' "${row}"; } > "${tmp}"
        if lint_absent "${tmp}" 2>/dev/null; then
            echo "lint self-test: FAIL (accepted planted absent.tsv row: ${row//$'\t'/ | })" >&2; fails=1
        fi
    done
    rm -f "${tmp}"
    (( fails == 0 )) && echo "lint self-test: PASS ($(( ${#planted[@]} + ${#planted_blocked[@]} + ${#planted_absent[@]} )) planted rows rejected; modes.tsv, blocked.tsv and absent.tsv clean)"
    return "${fails}"
}

# check_ordered QUIET LABEL < GOLDEN: each non-empty line must occur in LOG_CONTENT after the
# previous match. A line starting with `~` must also occur after the previous match but does not
# advance it: for lines whose order among themselves is not fixed, such as two sibling stages.
# CPU_ID_XX_HELLO lines only need to occur: APs print in no fixed order.
check_ordered() {
    local quiet="$1" label="$2" line rest prefix n=0 off=0
    while IFS= read -r line || [[ -n "${line}" ]]; do
        n=$((n + 1))
        [[ -z "${line}" ]] && continue
        if [[ "${line}" =~ ^CPU_ID_[0-9a-f][0-9a-f]_HELLO$ ]]; then
            [[ "${LOG_CONTENT}" == *"${line}"* ]] && continue
            [[ -n "${quiet}" ]] || echo "smoke: unordered fingerprint line ${n} ('${line}') NOT found anywhere in ${CHECK_WHAT} (${label}; log size: $(stat -c%s "${CHECK_LOG}" 2>/dev/null || echo 0))" >&2
            return 1
        fi
        rest="${LOG_CONTENT:off}"
        if [[ "${line}" == "~"* ]]; then
            [[ "${rest}" == *"${line#\~}"* ]] && continue
            [[ -n "${quiet}" ]] || echo "smoke: unordered fingerprint line ${n} ('${line#\~}') NOT found in ${CHECK_WHAT} after position ${off} (${label}; log size: $(stat -c%s "${CHECK_LOG}" 2>/dev/null || echo 0))" >&2
            return 1
        fi
        if [[ "${rest}" != *"${line}"* ]]; then
            [[ -n "${quiet}" ]] || echo "smoke: fingerprint line ${n} ('${line}') NOT found in ${CHECK_WHAT} after position ${off} (${label}; log size: $(stat -c%s "${CHECK_LOG}" 2>/dev/null || echo 0))" >&2
            return 1
        fi
        prefix="${rest%%"${line}"*}"
        off=$((off + ${#prefix} + ${#line}))
    done
    CHECKED_LINES=$((CHECKED_LINES + n))
}

# log_satisfied [quiet]: the whole check column holds for the current LOG.
log_satisfied() {
    local g
    LOG_CONTENT="$(cat "${CHECK_LOG}" 2>/dev/null)"
    CHECKED_LINES=0
    for g in ${CHECK}; do
        check_ordered "${1:-}" "tests/${g}" < "${REPO_ROOT}/tests/${g}" || return 1
    done
}

# Release logs must stay presentable: a line budget, no round/milestone tags, no klog TSC column.
release_checks() {
    local budget="${RELEASE_LINE_BUDGET:-40}" lines
    lines=$(wc -l < "${LOG}")
    if (( lines > budget )); then
        echo "smoke: release-mode line budget exceeded (${lines} > ${budget}); see design/kernel/boot-presentation.md §6" >&2
        return 1
    fi
    if grep -Eq '\b(R[0-9]+|M[0-9]+-[0-9]+)\b' "${LOG}"; then
        echo "smoke: release log contains a round/milestone identifier" >&2
        grep -Enm 3 '\b(R[0-9]+|M[0-9]+-[0-9]+)\b' "${LOG}" >&2
        return 1
    fi
    if grep -Eq '^\[ *[0-9]+\.[0-9]{6}\] ' "${LOG}"; then
        echo "smoke: release log contains klog lines (the ring drain is unmuted)" >&2
        grep -Enm 3 '^\[ *[0-9]+\.[0-9]{6}\] ' "${LOG}" >&2
        return 1
    fi
    echo "smoke: release-mode gates passed (lines=${lines}, budget=${budget}, no round tags or klog lines)"
}

# absent_checks: none of the texts absent.tsv forbids for this mode occurs in LOG.
absent_checks() {
    local text bad=0
    while IFS= read -r text; do
        if grep -aFq -- "${text}" "${LOG}"; then
            echo "smoke: ${MODE} log contains '${text}', which tools/smoke/absent.tsv forbids" >&2
            grep -aFnm 3 -- "${text}" "${LOG}" >&2
            bad=1
        fi
    done <<< "${ABSENT}"
    (( bad )) || echo "smoke: absent-text check passed ($(wc -l <<< "${ABSENT}") texts)"
    return "${bad}"
}

# Writer half of the uart FIFO: wait for the readiness marker, then inject and hold the pipe open.
inject_bytes() {
    local t0=${SECONDS} limit=$((8 * ${SMOKE_TIMEOUT_SCALE:-1}))
    # Bytes that arrive while OVMF owns the UART are the firmware's, so a uefi row waits as long as it runs.
    has uefi && limit=${TIMEOUT}
    if [[ -n "${WAIT_FOR}" ]]; then
        while (( SECONDS - t0 < limit )); do
            [[ -s "${LOG}" ]] && grep -q "${WAIT_FOR}" "${LOG}" 2>/dev/null && break
            sleep 0.1
        done
    fi
    sleep "${DELAY}"
    if has paced; then
        # One line per second: a burst longer than the guest's UART receive ring is truncated.
        printf '%b' "${INJECT}" | while IFS= read -r line; do printf '%s\n' "${line}"; sleep 1; done
    else
        printf '%b' "${INJECT}"
    fi
    sleep "${HOLD}"
}

# The ps2-type half: wait for a prompt after SHELL START, then type. A key sent earlier could overflow the keyboard's
# own queue, so there is no shorter limit than the run's. exec makes the typer the process the cleanup kills.
type_keys() {
    local t0=${SECONDS} scale="${SMOKE_TIMEOUT_SCALE:-1}"
    until awk '/SHELL START/ {s = 1} s && /\$ / {f = 1; exit} END {exit !f}' "${LOG}" 2>/dev/null; do
        (( SECONDS - t0 < TIMEOUT )) || return 0
        sleep 0.1
    done
    exec python3 -I "${REPO_ROOT}/tools/smoke/ps2-type.py" "${QEMU_MONITOR}" "${scale}" < <(printf '%b' "${INJECT}")
}

# `timeout TIMEOUT "$@"`, stopped early once the log satisfies the checks; an early stop
# returns 124 like a timeout.
run_watched() {
    timeout "${TIMEOUT}" "$@" &
    local qpid=$! wpid="" rc last=-1 size
    if (( EARLY_STOP )); then
        (
            while kill -0 "${qpid}" 2>/dev/null; do
                size=$(stat -c%s "${CHECK_LOG}" 2>/dev/null || echo 0)
                if [[ "${size}" != "${last}" ]]; then
                    last=${size}
                    if log_satisfied quiet; then
                        : > "${EARLY_FLAG}"
                        kill -TERM "${qpid}" 2>/dev/null
                        exit 0
                    fi
                fi
                sleep 0.1
            done
        ) &
        wpid=$!
    fi
    wait "${qpid}"; rc=$?
    if [[ -n "${wpid}" ]]; then kill "${wpid}" 2>/dev/null; wait "${wpid}" 2>/dev/null; fi
    [[ -f "${EARLY_FLAG}" && ${rc} -eq 143 ]] && rc=124
    return "${rc}"
}

# --- arguments ----------------------------------------------------------------------------
WITH_DISK=0 WIPE=0 PRINT=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        --with-disk) WITH_DISK=1 ;;
        --wipe) WIPE=1 ;;
        --print-cmd) PRINT=1 ;;
        --list) awk -F'\t' 'FNR == NR { if (!/^#/ && NF) b[$1] = $2; next }
                    !/^#/ && NF { s = ($1 in b) ? "blocked " b[$1] : ""
                                  if ($2 == "seq") { n = split($4, c, " ")
                                      for (i = 1; i <= n && s == ""; i++) if (c[i] in b) s = "blocked " b[c[i]] }
                                  printf "%-34s %-20s %-4s %s\n", $1, $2, $3, s }' "${BLOCKED_TSV}" "${MODES_TSV}"
                exit 0 ;;
        --lint) if [[ "${2:-}" == "--self-test" ]]; then lint_self_test
                else lint_table "${MODES_TSV}" && lint_blocked "${BLOCKED_TSV}" && lint_absent "${ABSENT_TSV}"; fi
                exit $? ;;
        -h|--help) usage; exit 0 ;;
        -*) echo "smoke: unknown flag $1" >&2; usage >&2; exit 2 ;;
        *) break ;;
    esac
    shift
done
[[ $# -eq 1 ]] || { usage >&2; exit 2; }
MODE="$1"
ROW="$(mode_row "${MODE}")"
if [[ -z "${ROW}" ]]; then
    echo "smoke: unknown mode '${MODE}' (--list shows the modes)" >&2
    exit 2
fi
IFS=$'\t' read -r _ PROFILE TIMEOUT CHECK INJECT HOLD <<< "${ROW}"
[[ "${PROFILE}" == "-" ]] && PROFILE=""
has() { qemu_has "${PROFILE}" "$1"; }
if ! lint_table <(printf '%s\n' "${ROW}") 2>/dev/null && ! has seq; then
    echo "smoke: the ${MODE} row does not lint; run tools/run-smoke.sh --lint" >&2
    exit 2
fi
BLOCKED="$(blocked_row "${MODE}")"
if [[ -n "${BLOCKED}" ]] && (( ! PRINT )) && [[ "${SMOKE_RUN_BLOCKED:-0}" != "1" ]]; then
    echo "smoke: ${MODE} blocked by ${BLOCKED%%$'\t'*}: ${BLOCKED#*$'\t'} (SMOKE_RUN_BLOCKED=1 boots it anyway)"
    exit 77
fi

if has seq; then
    for child in ${CHECK}; do
        if (( PRINT )); then bash "$0" --print-cmd "${child}"; echo; continue; fi
        echo "[${MODE}] running ${child}"
        bash "$0" "${child}"
        rc=$?
        if (( rc == 77 )); then
            echo "smoke: ${MODE} skipped at ${child}" >&2
            exit 77
        elif (( rc != 0 )); then
            echo "smoke: ${MODE} FAILED at ${child} (rc=${rc})" >&2
            # Under the row's own name the log survives a retry, which overwrites the child's.
            d="${SMOKE_LOG_DIR:-${REPO_ROOT}/build/smoke}"; cp "${d}/${child}.log" "${d}/${MODE}.log" 2>/dev/null
            exit "${rc}"
        fi
    done
    (( PRINT )) || echo "smoke: ${MODE} passed (${CHECK})"
    exit 0
fi

# --- resolve the mode (no side effects) ---------------------------------------------------
if (( WITH_DISK )) && ! has pdxb && ! has pdxb-fresh && ! has pdxb-enc; then PROFILE+="${PROFILE:+,}pdxb"; fi
if (( WITH_DISK )) && ! has q35 && ! has uefi; then PROFILE+=",q35"; fi
TIMEOUT=$((TIMEOUT * ${SMOKE_TIMEOUT_SCALE:-1}))
SMOKE_LOG_DIR="${SMOKE_LOG_DIR:-${REPO_ROOT}/build/smoke}"
LOG="${SMOKE_LOG_DIR}/${MODE}.log"
EARLY_FLAG="${LOG}.early"
# The goldens of a netconsole mode are checked against the receiver's capture instead of the serial log.
CHECK_LOG="${LOG}" CHECK_WHAT="serial log"
if has netconsole; then CHECK_LOG="${LOG}.netcon" CHECK_WHAT="netconsole capture"; fi
QEMU_KERNEL="${REPO_ROOT}/build/kernel.elf"
# The image without test rows (tools/build/images.tsv); its klog policy is release.
if has product || has release; then QEMU_KERNEL="${REPO_ROOT}/build/kernel-product.elf"; fi
QEMU_MEM_MB="${SMOKE_MEM_MB:-256}"

BUILD_STEP=build
[[ -n "${SMOKE_SKIP_BUILD:-}" ]] && BUILD_STEP=skip
ABSENT="$(absent_texts "${MODE}")"

# The verdict needs the whole run when the disk must see a clean umount, the release
# line budget or an absent text must see the full log, or QEMU must exit by itself.
EARLY_STOP=1
if [[ "${SMOKE_FULL_TIMEOUT:-0}" == "1" ]] || has release || has pdxb || has pdxb-fresh || has exits \
    || [[ -n "${ABSENT}" ]]; then EARLY_STOP=0; fi

SERIAL="file:${LOG}"
if has uart || has shell; then
    FIFO="/tmp/paideia-os-uart-rx-$$"
    SERIAL="pipe:${FIFO}"
    WAIT_FOR="PREEMPT OK" DELAY=0  # after the empty-ring RX and tick-counting witnesses, before the wire poll
    has shell && WAIT_FOR="SHELL START" DELAY=0.3
    # Typeahead: inject once uart_init has run, before the boot RX witnesses and any reader exist.
    [[ "${SMOKE_INJECT_EARLY:-0}" == 1 ]] && WAIT_FOR="PaideiaOS" DELAY=0
    if [[ "${INJECT}" == @* ]]; then INJECT="$(cat "${REPO_ROOT}/tests/${INJECT#@}")"; fi
fi

has ps2-type && QEMU_MONITOR="/tmp/paideia-os-mon-$$.sock"

MKFS_ARGS=()
if has pdxb || has pdxb-fresh || has pdxb-enc; then
    if [[ -n "${CLAUDE_JOB_DIR:-}" ]]; then
        QEMU_DISK_IMG="${DISK_IMAGE_PATH:-${CLAUDE_JOB_DIR}/tmp/pdxb-smoke.img}"
    else
        QEMU_DISK_IMG="${DISK_IMAGE_PATH:-/tmp/paideia-pdxb-smoke.img}"
    fi
    if has pdxb-enc; then
        # Its own file, so the persistent image the phase-2 smokes reopen survives.
        QEMU_DISK_IMG="${QEMU_DISK_IMG%.img}-enc.img"
        MKFS_ARGS=(--force "${QEMU_DISK_IMG}" --encrypt --passphrase-file "${REPO_ROOT}/tests/pdxb/enc-smoke.passphrase")
    elif (( WIPE )) || has pdxb-fresh; then
        MKFS_ARGS=(--force "${QEMU_DISK_IMG}")
    elif [[ ! -f "${QEMU_DISK_IMG}" ]]; then
        MKFS_ARGS=("${QEMU_DISK_IMG}")
    fi
fi
# Profiles that boot with a 16 MiB zeroed scratch disk, each its own file (QEMU locks an image it opens),
# and the qemu.sh variable naming it.
BLANKS=()
for b in nvme-blank:QEMU_NVME_IMG ahci-blank:QEMU_AHCI_IMG usb-storage:QEMU_USB_IMG; do
    has "${b%%:*}" && BLANKS+=("${b#*:}") && printf -v "${b#*:}" '%s' "<mktemp paideia-blank-XXXXXX.img>"
done
rm_blanks() { local v; for v in "${BLANKS[@]}"; do [[ -f "${!v}" ]] && rm -f "${!v}"; done; return 0; }
has tpm-crb && QEMU_TPM_SOCK="/tmp/paideia-os-swtpm-$$.sock"
if has uefi; then
    # One ESP per kernel image, so modes of different images never overwrite each other's.
    ESP_DIR="${REPO_ROOT}/build/uefi"
    [[ "${QEMU_KERNEL}" == */kernel.elf ]] || ESP_DIR+="/$(basename "${QEMU_KERNEL}" .elf)"
    QEMU_ESP="${ESP_DIR}/paideia-esp.img"
    OVMF_VARS_COPY="${ESP_DIR}/OVMF_VARS-run.fd"
    ESP_ARGS=(esp --skip-builds --kernel="${QEMU_KERNEL}" --out-dir="${ESP_DIR}")
    QEMU_DRY_RUN=1 qemu_ovmf_args "${OVMF_VARS_COPY}"
    case $? in
        77) echo "smoke: ${MODE} skipped (no OVMF; apt install ovmf, or set PAIDEIA_OVMF)"; exit 77 ;;
        0) ;;
        *) exit 2 ;;
    esac
fi

if (( PRINT )); then
    qemu_cmd "${PROFILE}" "${SERIAL}" || exit 2
    echo "mode:    ${MODE}"
    [[ -n "${BLOCKED}" ]] && echo "blocked: ${BLOCKED%%$'\t'*} (${BLOCKED#*$'\t'})"
    echo "build:   ${BUILD_STEP}"
    echo "timeout: ${TIMEOUT}"
    echo "early:   $( (( EARLY_STOP )) && echo on || echo off)"
    echo "check:   ${CHECK}"
    if [[ -n "${ABSENT}" ]]; then while IFS= read -r t; do echo "absent:  ${t}"; done <<< "${ABSENT}"; fi
    (( ${#MKFS_ARGS[@]} )) && echo "setup:   PDXB_IMAGE_SIZE_MIB=${PDXB_IMAGE_SIZE_MIB:-128} tools/image/mkfs-pdxb.sh ${MKFS_ARGS[*]}"
    for v in "${BLANKS[@]}"; do echo "setup:   dd 16 MiB of zeros into ${!v}"; done
    has tpm-crb && echo "setup:   swtpm socket --tpm2 --tpmstate dir=<mktemp -d> --ctrl type=unixio,path=${QEMU_TPM_SOCK} --terminate"
    has responder && echo "setup:   PORT=5555 PAYLOAD=PONG HANG=${TIMEOUT} tools/smoke/net-smoke-httpd.sh"
    has netconsole && echo "setup:   tools/hw/netconsole-recv.py --port ${NETCON_PORT} --out ${CHECK_LOG} (the checks read it)"
    has uefi && echo "setup:   tools/image/mkimage.sh ${ESP_ARGS[*]} (when ${QEMU_ESP} is missing or older than the kernel or the stub)"
    if has uart || has shell; then
        printf 'inject:  %q wait_for=%q delay=%s hold=%s\n' "${INJECT}" "${WAIT_FOR}" "${DELAY}" "${HOLD}"
    fi
    has ps2-type && echo "type:    $(keys_of "${INJECT}")"
    printf 'qemu:   '
    for a in "${QEMU_CMD[@]}"; do
        if [[ "${a}" =~ ^[A-Za-z0-9_./:=,+@%-]+$ ]]; then printf ' %s' "${a}"; else printf ' %q' "${a}"; fi
    done
    echo
    exit 0
fi

# --- prerequisites and build --------------------------------------------------------------
if ! command -v qemu-system-x86_64 >/dev/null 2>&1; then
    echo "smoke: qemu-system-x86_64 not found; skipping" >&2
    exit 77
fi
if has netconsole && ! command -v python3 >/dev/null 2>&1; then
    echo "smoke: ${MODE} skipped (the netconsole receiver needs python3)" >&2
    exit 77
fi
if has responder && ! command -v python3 >/dev/null 2>&1 && ! command -v nc >/dev/null 2>&1; then
    echo "smoke: ${MODE} skipped (the host responder needs python3 or nc)" >&2
    exit 77
fi
if has x2apic && [[ ! -r /dev/kvm ]]; then
    echo "smoke: ${MODE} skipped (the x2apic profile runs under KVM; /dev/kvm is not readable)" >&2
    exit 77
fi
if has tpm-crb && ! command -v swtpm >/dev/null 2>&1; then
    echo "smoke: ${MODE} skipped (QEMU's TPM talks to swtpm, which is not installed; apt install swtpm)" >&2
    exit 77
fi
if has ps2-type && ! command -v python3 >/dev/null 2>&1; then
    echo "smoke: ${MODE} skipped (typing through the monitor needs python3)" >&2
    exit 77
fi
if [[ "${BUILD_STEP}" == build ]]; then
    "${REPO_ROOT}/tools/build.sh" >/dev/null 2>&1 || { echo "smoke: build failed" >&2; exit 2; }
fi
[[ -f "${QEMU_KERNEL}" ]] || { echo "smoke: ${QEMU_KERNEL} not found; run bash tools/build.sh" >&2; exit 2; }

# Past the end of guest RAM, .bss writes are dropped and reads return 0.
if ! has uefi; then
    img_end=0
    while read -r _ _ _ paddr _ memsz _; do
        (( paddr + memsz > img_end )) && img_end=$((paddr + memsz))
    done < <(readelf -lW "${QEMU_KERNEL}" | grep -E '^\s*LOAD')
    img_end_mb=$(((img_end + 1048575) / 1048576))
    if (( img_end_mb > QEMU_MEM_MB - 16 )); then
        echo "smoke: kernel image ends at ${img_end_mb} MiB; guest RAM is ${QEMU_MEM_MB} MiB (need 16 MiB headroom). Raise SMOKE_MEM_MB." >&2
        exit 1
    fi
fi

# --- setup --------------------------------------------------------------------------------
mkdir -p "${SMOKE_LOG_DIR}"
rm -f "${LOG}" "${CHECK_LOG}" "${EARLY_FLAG}"

if (( ${#MKFS_ARGS[@]} )); then
    mkdir -p -- "$(dirname -- "${QEMU_DISK_IMG}")"
    PDXB_IMAGE_SIZE_MIB="${PDXB_IMAGE_SIZE_MIB:-128}" "${REPO_ROOT}/tools/image/mkfs-pdxb.sh" "${MKFS_ARGS[@]}" \
        >/dev/null 2>"${LOG}.mkfs"
    rc=$?
    if (( rc != 0 )); then
        if (( rc == 3 )); then
            echo "smoke: mkfs-pdxb binary not built (src/tools/mkfs-pdxb); run bash tools/build.sh" >&2
        else
            echo "smoke: tools/image/mkfs-pdxb.sh failed (rc=${rc})" >&2
        fi
        cat "${LOG}.mkfs" >&2
        exit 1
    fi
fi
for v in "${BLANKS[@]}"; do
    printf -v "${v}" '%s' "$(mktemp -t paideia-blank-XXXXXX.img)"
    if ! dd if=/dev/zero of="${!v}" bs=1M count=16 status=none 2>/dev/null; then
        echo "smoke: failed to provision blank disk ${!v}" >&2
        rm_blanks
        exit 1
    fi
done
# The ESP holds copies of QEMU_KERNEL and the stub; rebuild it whenever either is newer.
if has uefi; then
    stub="${REPO_ROOT}/build/uefi/uefi_stub.efi"
    if [[ ! -f "${stub}" ]] && ! bash "${REPO_ROOT}/tools/build/build-uefi-stub.sh" >"${LOG}.esp" 2>&1; then
        echo "smoke: tools/build/build-uefi-stub.sh failed (${LOG}.esp)" >&2
        exit 2
    fi
    if [[ ! -f "${QEMU_ESP}" || "${QEMU_ESP}" -ot "${QEMU_KERNEL}" || "${QEMU_ESP}" -ot "${stub}" ]]; then
        bash "${REPO_ROOT}/tools/image/mkimage.sh" "${ESP_ARGS[@]}" >"${LOG}.esp" 2>&1
        rc=$?
        if (( rc == 2 )); then
            echo "smoke: ${MODE} skipped ($(tail -n1 "${LOG}.esp"))"
            exit 77
        elif (( rc != 0 )); then
            echo "smoke: tools/image/mkimage.sh esp failed (rc=${rc}; ${LOG}.esp)" >&2
            exit 2
        fi
    fi
    qemu_ovmf_args "${OVMF_VARS_COPY}" || exit 2
fi
if ! qemu_cmd "${PROFILE}" "${SERIAL}"; then
    rm_blanks
    exit 2
fi

RESPONDER="" RECEIVER="" READER="" WRITER="" TYPER="" SWTPM="" TPM_DIR=""
# QEMU connects to swtpm's socket at start-up and fails without it; --terminate ends swtpm when QEMU goes.
if has tpm-crb; then
    TPM_DIR="$(mktemp -d -t paideia-swtpm-XXXXXX)"
    rm -f "${QEMU_TPM_SOCK}"
    swtpm socket --tpm2 --tpmstate "dir=${TPM_DIR}" --ctrl "type=unixio,path=${QEMU_TPM_SOCK}" --terminate \
        >"${LOG}.swtpm" 2>&1 &
    SWTPM=$!
    for _ in $(seq 100); do [[ -S "${QEMU_TPM_SOCK}" ]] || ! kill -0 "${SWTPM}" 2>/dev/null && break; sleep 0.05; done
    if [[ ! -S "${QEMU_TPM_SOCK}" ]]; then
        echo "smoke: swtpm never opened ${QEMU_TPM_SOCK} (${LOG}.swtpm)" >&2
        kill "${SWTPM}" 2>/dev/null; rm -rf "${TPM_DIR}"; rm_blanks
        exit 1
    fi
fi
if has responder; then
    # The guest dials 10.0.2.2:5555, SLIRP's alias for host loopback; a hostfwd of 5555 would collide with this listener.
    # It waits as long as the guest may run: a loaded host boots slower than any fixed limit.
    RESPONDER_READY="${LOG}.responder-ready"; rm -f "${RESPONDER_READY}"
    PORT=5555 PAYLOAD=PONG READY="${RESPONDER_READY}" HANG="${TIMEOUT}" "${REPO_ROOT}/tools/smoke/net-smoke-httpd.sh" &
    RESPONDER=$!
    # A loaded host can start python late; the guest must never dial before the listener exists.
    for _ in $(seq 200); do [[ -f "${RESPONDER_READY}" ]] || ! kill -0 "${RESPONDER}" 2>/dev/null && break; sleep 0.05; done
    [[ -f "${RESPONDER_READY}" ]] || { echo "smoke: responder never listened on 5555" >&2; kill "${RESPONDER}" 2>/dev/null; exit 1; }
    echo "smoke: qemu start at $(date +%s.%N | cut -c1-14)" >&2
fi
# The guest sends to 10.0.2.2, which SLIRP delivers to host loopback; a datagram sent before the bind is lost.
if has netconsole; then
    NETCON_READY="${LOG}.netcon-ready"; rm -f "${NETCON_READY}"
    python3 -I "${REPO_ROOT}/tools/hw/netconsole-recv.py" --port "${NETCON_PORT}" --out "${CHECK_LOG}" \
        --ready "${NETCON_READY}" --duration $((TIMEOUT + 20)) 2>"${LOG}.netcon-err" &
    RECEIVER=$!
    trap 'kill "${RECEIVER}" 2>/dev/null' EXIT
    for _ in $(seq 200); do [[ -f "${NETCON_READY}" ]] || ! kill -0 "${RECEIVER}" 2>/dev/null && break; sleep 0.05; done
    if [[ ! -f "${NETCON_READY}" ]]; then
        echo "smoke: netconsole receiver never bound ${NETCON_PORT} (${LOG}.netcon-err)" >&2; kill "${RECEIVER}" 2>/dev/null; exit 1
    fi
fi
# QEMU opens each FIFO end only once a peer holds the other, so reader and writer start first.
if has uart || has shell; then
    rm -f "${FIFO}.in" "${FIFO}.out"
    mkfifo "${FIFO}.in" "${FIFO}.out"
    if command -v stdbuf >/dev/null 2>&1; then
        stdbuf -oL cat "${FIFO}.out" > "${LOG}" &
    else
        cat "${FIFO}.out" > "${LOG}" &
    fi
    READER=$!
    inject_bytes > "${FIFO}.in" &
    WRITER=$!
fi
if has ps2-type; then
    type_keys &
    TYPER=$!
fi

# --- boot ---------------------------------------------------------------------------------
T0=${SECONDS}
run_watched "${QEMU_CMD[@]}" >/dev/null 2>"${LOG}.qemu-err"
QEMU_RC=$?

# QEMU held the only write end of the serial FIFO, so the reader is at EOF; let it drain the tail.
for _ in 1 2 3 4 5 6 7 8 9 10; do [[ -n "${READER}" ]] && kill -0 "${READER}" 2>/dev/null || break; sleep 0.1; done
for pid in ${WRITER} ${READER} ${RESPONDER} ${RECEIVER} ${TYPER} ${SWTPM}; do kill "${pid}" 2>/dev/null; done
for pid in ${WRITER} ${READER} ${RESPONDER} ${RECEIVER} ${TYPER} ${SWTPM}; do wait "${pid}" 2>/dev/null; done
[[ -n "${RECEIVER}" ]] && sed -n 's/^/smoke: /p' "${LOG}.netcon-err" | tail -n 3 >&2
[[ -n "${FIFO:-}" ]] && rm -f "${FIFO}.in" "${FIFO}.out"
[[ -n "${QEMU_MONITOR:-}" ]] && rm -f "${QEMU_MONITOR}"
[[ -n "${TPM_DIR}" ]] && rm -rf "${TPM_DIR}" "${QEMU_TPM_SOCK}"
rm_blanks

# --- verdict ------------------------------------------------------------------------------
if [[ -f "${EARLY_FLAG}" ]]; then
    rm -f "${EARLY_FLAG}"
    echo "smoke: expected output complete; QEMU stopped after ~$((SECONDS - T0)) s of ${TIMEOUT} s (SMOKE_FULL_TIMEOUT=1 runs to the limit)"
fi
if has exits && (( QEMU_RC != 0 )); then
    echo "smoke: ${MODE} expected the guest to power QEMU off (rc=${QEMU_RC}; 124 means it was still running at the timeout)" >&2
    exit 1
fi
# 124 is the timeout every boot ends in. isa-debug-exit codes (33 success, 35 failure) mean the kernel
# bailed out by hand, never a pass.
if (( QEMU_RC != 0 && QEMU_RC != 124 )); then
    echo "smoke: qemu exited with rc=${QEMU_RC}" >&2
    sed 's/^/qemu: /' "${LOG}.qemu-err" | head -5 >&2
    exit 1
fi
log_satisfied || exit 1
echo "smoke: fingerprint check passed (all ${CHECKED_LINES} lines found in order)"
if [[ -n "${ABSENT}" ]]; then absent_checks || exit 1; fi
if has release; then release_checks || exit 1; fi
exit 0
