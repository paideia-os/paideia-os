#!/usr/bin/env python3
"""Filter a NUL-separated .pdx list (stdin) to those compile-one.sh would rebuild, so
cached files cost one stat instead of one bash process. Same conditions as compile-one.sh.

Usage: stale-pdx.py <strip-prefix>   (env: BUILD_DIR, PAIDEIA_AS_ID, NO_INCREMENTAL)
"""
import os
import sys

prefix = sys.argv[1].rstrip("/") + "/" if sys.argv[1] else "/"
build, cc_id = os.environ["BUILD_DIR"], os.environ.get("PAIDEIA_AS_ID", "")
script_mtime = os.stat(os.path.join(os.path.dirname(os.path.abspath(__file__)), "compile-one.sh")).st_mtime_ns


def stale(pdx):
    if os.environ.get("NO_INCREMENTAL") or not cc_id:
        return True
    rel = pdx[len(prefix):] if pdx.startswith(prefix) else pdx
    obj = os.path.join(build, rel[:-4] + ".o")
    try:
        o = os.stat(obj).st_mtime_ns
        with open(obj + ".cc") as f:
            if f.readline().rstrip("\n") != cc_id:
                return True
        return os.stat(pdx).st_mtime_ns > o or script_mtime > o
    except OSError:
        return True


out = [p for p in sys.stdin.buffer.read().decode().split("\0") if p and stale(p)]
sys.stdout.write("".join(p + "\0" for p in out))
