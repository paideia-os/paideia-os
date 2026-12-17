#!/usr/bin/env python3
"""Filter a NUL-separated .pdx list (stdin) to those compile-one.sh would rebuild, so
cached files cost one stat instead of one bash process. Same conditions as compile-one.sh.

Stale files found in compile-one.sh's content-addressed store are restored here (same key and
layout), so only real misses reach the compiler.

Usage: stale-pdx.py <strip-prefix>   (env: BUILD_DIR, PAIDEIA_AS, PAIDEIA_AS_ID, NO_INCREMENTAL, PAIDEIA_CAS)
"""
import hashlib
import os
import shutil
import sys

prefix = sys.argv[1].rstrip("/") + "/" if sys.argv[1] else "/"
build, cc_id = os.environ["BUILD_DIR"], os.environ.get("PAIDEIA_AS_ID", "")
script = os.path.join(os.path.dirname(os.path.abspath(__file__)), "compile-one.sh")
script_mtime = os.stat(script).st_mtime_ns
cas = os.environ.get("PAIDEIA_CAS") or os.path.join(os.path.expanduser("~"), ".cache", "paideia", "cas")
memo = None
if cas != "off" and cc_id and os.environ.get("PAIDEIA_AS") and not os.environ.get("NO_INCREMENTAL"):
    memo_path = os.path.join(cas, "cc", hashlib.sha256(cc_id.encode()).hexdigest()[:32])
    try:
        with open(memo_path, "rb") as f:
            memo = f.read()
    except OSError:
        h = hashlib.sha256()
        with open(os.environ["PAIDEIA_AS"], "rb") as f:
            for chunk in iter(lambda: f.read(1 << 20), b""):
                h.update(chunk)
        memo = (h.hexdigest() + "\n").encode()  # the `sha256sum | cut -c1-64` line compile-one.sh writes
        os.makedirs(os.path.dirname(memo_path), exist_ok=True)
        with open(memo_path + ".tmp%d" % os.getpid(), "wb") as f:
            f.write(memo)
        os.replace(memo_path + ".tmp%d" % os.getpid(), memo_path)
    if memo is not None:
        with open(script, "rb") as f:
            script_bytes = f.read()


def same_bytes(a, b):
    try:
        if os.stat(a).st_size != os.stat(b).st_size:
            return False
        with open(a, "rb") as fa, open(b, "rb") as fb:
            return fa.read() == fb.read()
    except OSError:
        return False


def restore(pdx, obj):
    """Copy a stored object for pdx into place; False on a miss."""
    with open(pdx, "rb") as f:
        src = f.read()
    key = hashlib.sha256(memo + src + script_bytes).hexdigest()
    ent = os.path.join(cas, key[:2], key)
    if not (os.path.isfile(ent + ".o") and os.path.isfile(ent + ".diag")):
        return False
    os.makedirs(os.path.dirname(obj), exist_ok=True)
    for stale in (obj + ".cc",):
        if os.path.exists(stale):
            os.remove(stale)
    if not same_bytes(ent + ".o", obj):  # early cutoff: unchanged bytes keep the old mtime
        shutil.copyfile(ent + ".o", obj + ".tmp")
        os.replace(obj + ".tmp", obj)
    with open(ent + ".diag", encoding="utf-8", errors="surrogateescape") as f:
        diag = f.read().replace("@SRC@", pdx)
    with open(obj + ".diag", "w", encoding="utf-8", errors="surrogateescape") as f:
        f.write(diag)
    os.utime(ent + ".o")
    with open(obj + ".cc", "w") as f:
        f.write(cc_id + "\n")
    return True


def stale(pdx):
    if os.environ.get("NO_INCREMENTAL") or not cc_id:
        return True
    rel = pdx[len(prefix):] if pdx.startswith(prefix) else pdx
    obj = os.path.join(build, rel[:-4] + ".o")
    try:
        os.stat(obj)
        o = os.stat(obj + ".cc").st_mtime_ns  # verified-at stamp (compile-one.sh early cutoff)
        with open(obj + ".cc") as f:
            if f.readline().rstrip("\n") != cc_id:
                return True
        return os.stat(pdx).st_mtime_ns > o or script_mtime > o
    except OSError:
        return True


def obj_of(pdx):
    rel = pdx[len(prefix):] if pdx.startswith(prefix) else pdx
    return os.path.join(build, rel[:-4] + ".o")


out = [p for p in sys.stdin.buffer.read().decode().split("\0")
       if p and stale(p) and not (memo is not None and restore(p, obj_of(p)))]
sys.stdout.write("".join(p + "\0" for p in out))
