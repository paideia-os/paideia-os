#!/usr/bin/env bash
# Captures a real ThinkPad T14 G4 boot over a USB-serial adapter into
# build/mvp/T14G4-capture-<UTC>.log (each line UTC-stamped) and scores it against
# tests/expected-t14-fidelity.golden: every golden line must appear, in order.
# Procedure: tools/hw/README.md. --replay re-scores an existing log; run-qemu-t14fidelity.sh uses it.
#
# Usage: capture-t14-boot.sh [--device /dev/ttyUSB0] [--baud 115200] [--timeout 120] [--replay <log>]
# Exit:  0 all golden lines seen, 1 some missing, 2 tool/device/log error, 3 no serial bytes, 4 bad args.
set -uo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "capture-t14-boot: not in a git tree" >&2; exit 4; }
GOLDEN_PATH="${REPO_ROOT}/tests/expected-t14-fidelity.golden"
DEVICE=/dev/ttyUSB0 BAUD=115200 TIMEOUT=120 REPLAY_PATH=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --device)    DEVICE="${2:?}"; shift 2 ;;
        --device=*)  DEVICE="${1#*=}"; shift ;;
        --baud)      BAUD="${2:?}"; shift 2 ;;
        --baud=*)    BAUD="${1#*=}"; shift ;;
        --timeout)   TIMEOUT="${2:?}"; shift 2 ;;
        --timeout=*) TIMEOUT="${1#*=}"; shift ;;
        --replay)    REPLAY_PATH="${2:?}"; shift 2 ;;
        --replay=*)  REPLAY_PATH="${1#*=}"; shift ;;
        -h|--help)   sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "capture-t14-boot: unknown argument: $1" >&2; exit 4 ;;
    esac
done

err() { echo "capture-t14-boot: $*" >&2; exit 2; }
need() { command -v "$1" >/dev/null 2>&1 || err "missing prerequisite: $1"; }
need python3
[[ -f "${GOLDEN_PATH}" ]] || err "golden missing at ${GOLDEN_PATH}"

score() {
    python3 - "$1" "${GOLDEN_PATH}" <<'PY'
import sys
log = open(sys.argv[1], "rb").read()
golden = [l.rstrip("\n") for l in open(sys.argv[2], encoding="utf-8") if l.strip() and not l.startswith("#")]
cursor, missing = 0, 0
for line in golden:
    needle = line.encode()
    idx = log.find(needle, cursor)
    if idx >= 0:
        cursor = idx + len(needle)
    missing += idx < 0
    print(f"  {'-' if idx < 0 else '+'} {line}")
print(f"[capture-t14-boot] {'FAIL' if missing else 'OK'}: {len(golden) - missing}/{len(golden)} golden lines in order")
sys.exit(1 if missing else 0)
PY
}

if [[ -n "${REPLAY_PATH}" ]]; then
    [[ -s "${REPLAY_PATH}" ]] || err "--replay log missing or empty: ${REPLAY_PATH}"
    score "${REPLAY_PATH}"
    exit $?
fi

need stty
need timeout
[[ -e "${DEVICE}" ]] || err "no serial adapter at ${DEVICE} (check dmesg; pass --device)"
[[ -r "${DEVICE}" && -w "${DEVICE}" ]] || err "${DEVICE} not read/writable; add yourself to the dialout group"
# 8N1, no flow control, raw: what the kernel's COM1 init programs (design/kernel/serial-console-fallback.md).
stty -F "${DEVICE}" "${BAUD}" cs8 -cstopb -parenb -crtscts -ixon -ixoff raw -echo >/dev/null 2>&1 \
    || err "stty failed on ${DEVICE} at ${BAUD}"

mkdir -p "${REPO_ROOT}/build/mvp"
LOG="${REPO_ROOT}/build/mvp/T14G4-capture-$(date -u +%Y%m%dT%H%M%SZ).log"
: > "${LOG}"
echo "[capture-t14-boot] listening on ${DEVICE} for ${TIMEOUT}s, log ${LOG}"
echo "*** Cold-power the T14 now; press F12 at the Lenovo splash and pick the USB stick."

CAT=(cat)
command -v stdbuf >/dev/null 2>&1 && CAT=(stdbuf -oL cat)
timeout --preserve-status "${TIMEOUT}" "${CAT[@]}" "${DEVICE}" | python3 -u -c '
import sys, datetime
def stamp():
    now = datetime.datetime.now(datetime.timezone.utc)
    return now.strftime("%Y-%m-%dT%H:%M:%S.") + f"{now.microsecond // 1000:03d}Z"
buf, out = bytearray(), sys.stdout.buffer
while True:
    chunk = sys.stdin.buffer.read1(4096)
    if not chunk:
        if buf:   # keep a trailing partial line rather than drop it
            out.write(f"[{stamp()}] ".encode() + bytes(buf) + b" (no-EOL)\n")
        break
    buf.extend(chunk)
    while (nl := buf.find(b"\n")) >= 0:
        line = bytes(buf[:nl]).removesuffix(b"\r")
        del buf[:nl + 1]
        out.write(f"[{stamp()}] ".encode() + line + b"\n")
        out.flush()
' > "${LOG}"
rc=$?
# 124/143: the capture window closed by timeout, the normal end.
[[ ${rc} -eq 0 || ${rc} -eq 124 || ${rc} -eq 143 ]] || echo "capture-t14-boot: capture pipeline exited ${rc}" >&2

if [[ ! -s "${LOG}" ]]; then
    echo "capture-t14-boot: no serial bytes in ${TIMEOUT}s: check boot order and Secure Boot, TX/RX wiring, --device and --baud" >&2
    exit 3
fi
score "${LOG}"
rc=$?
if [[ ${rc} -ne 0 ]]; then
    echo "[capture-t14-boot] last 60 lines of ${LOG}:" >&2
    tail -n 60 "${LOG}" >&2
fi
exit ${rc}
