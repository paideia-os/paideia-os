#!/usr/bin/env bash
# Host TCP responder for the smoke `responder` profile (tools/run-smoke.sh): until HANG, accepts
# each connection on 127.0.0.1:PORT, drains what the guest sends, replies PAYLOAD, closes.
# Env: PORT (5555), PAYLOAD (PONG; the R94 golden pins its length), READY (a file created once it
# listens), HANG (3: seconds to serve). Exit: 0 served, 1 no python3/nc or bind refused, 124 no client.
set -u

PORT="${PORT:-5555}" PAYLOAD="${PAYLOAD:-PONG}" HANG="${HANG:-3}"
export PORT PAYLOAD HANG

if command -v python3 >/dev/null 2>&1; then
    exec python3 - <<'PYEOF'
import os, socket, sys, time

port, payload, hang = int(os.environ["PORT"]), os.environ["PAYLOAD"].encode(), float(os.environ["HANG"])
srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
try:
    srv.bind(("127.0.0.1", port))
except OSError as e:
    print(f"net-smoke-httpd: bind port {port} refused: {e}", file=sys.stderr)
    sys.exit(1)
srv.listen(16)
print(f"net-smoke-httpd: listening on {port} at {time.time():.3f}", file=sys.stderr, flush=True)
if os.environ.get("READY"):
    open(os.environ["READY"], "w").close()
# Every guest on this host reaches 127.0.0.1:PORT through SLIRP, so serve each caller until the
# deadline: a single-shot listener let a parallel smoke's guest take the one connection.
deadline, served = time.monotonic() + hang, 0
while (left := deadline - time.monotonic()) > 0:
    srv.settimeout(left)
    try:
        conn, peer = srv.accept()
    except socket.timeout:
        break
    print(f"net-smoke-httpd: client {peer[0]}:{peer[1]} at {time.time():.3f}", file=sys.stderr, flush=True)
    try:
        conn.settimeout(0.5)   # the guest sends a short probe; never block on more
        try:
            conn.recv(4096)
        except socket.timeout:
            pass
        conn.sendall(payload)
        served += 1
    except OSError:
        pass
    finally:
        try:
            conn.shutdown(socket.SHUT_RDWR)
        except OSError:
            pass
        conn.close()
srv.close()
if not served:
    print(f"net-smoke-httpd: no client within {hang}s", file=sys.stderr)
    sys.exit(124)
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
