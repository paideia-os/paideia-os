#!/usr/bin/env bash
# Single-shot host TCP responder for the smoke `responder` profile (tools/run-smoke.sh):
# accepts one connection on 127.0.0.1:PORT, drains what the guest sends, replies PAYLOAD, closes.
# Env: PORT (5555), PAYLOAD (PONG; the R94 golden pins its length), HANG (3: seconds to wait
# for a client). Exit: 0 served, 1 no python3/nc or bind refused, 124 no client within HANG.
set -u

PORT="${PORT:-5555}" PAYLOAD="${PAYLOAD:-PONG}" HANG="${HANG:-3}"
export PORT PAYLOAD HANG

if command -v python3 >/dev/null 2>&1; then
    exec python3 - <<'PYEOF'
import os, socket, sys

port, payload, hang = int(os.environ["PORT"]), os.environ["PAYLOAD"].encode(), float(os.environ["HANG"])
srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
try:
    srv.bind(("127.0.0.1", port))
except OSError as e:
    print(f"net-smoke-httpd: bind port {port} refused: {e}", file=sys.stderr)
    sys.exit(1)
srv.listen(1)
srv.settimeout(hang)
try:
    conn, _ = srv.accept()
except socket.timeout:
    print(f"net-smoke-httpd: no client within {hang}s", file=sys.stderr)
    sys.exit(124)
try:
    conn.settimeout(0.5)   # the guest sends a short probe; never block on more
    try:
        conn.recv(4096)
    except socket.timeout:
        pass
    conn.sendall(payload)
finally:
    try:
        conn.shutdown(socket.SHUT_RDWR)
    except OSError:
        pass
    conn.close()
    srv.close()
PYEOF
fi

if command -v nc >/dev/null 2>&1; then
    # OpenBSD nc closes on stdin EOF with -N; other variants take -q SECONDS.
    if nc -h 2>&1 | grep -q -- '-N'; then
        printf '%s' "${PAYLOAD}" | nc -l -N "${PORT}"
    else
        printf '%s' "${PAYLOAD}" | nc -l -q 1 "${PORT}"
    fi
    exit $?
fi

echo "net-smoke-httpd: neither python3 nor nc found" >&2
exit 1
