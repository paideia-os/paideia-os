#!/usr/bin/env python3
"""Fingerprint coverage gate (design/testing/fingerprint-coverage.md).

Every "OK" marker the tree can print is asserted by a golden a smoke mode loads, every such golden
"OK" line has an emitter, and every golden under tests/ is loaded by a mode, unless a row of
rules/fingerprint-allowlist.tsv says why not. Run by tools/build.sh and the push hook. Every run
first proves the checker on planted violations; --self-test runs only that.
"""
import os
import re
import subprocess
import sys
import tempfile

RULES = 'tools/gates/rules/fingerprint-allowlist.tsv'
MODES = 'tools/smoke/modes.tsv'
KINDS = ('unasserted', 'unemitted', 'unloaded')
REASON_MAX = 100
# Below these the extractor has stopped matching; the tree has not got cleaner.
MIN_EMITTED, MIN_ASSERTED = 120, 60

PDX_LET = r'^\s*(?:pub\s+)?let\s+(?:mut\s+)?[A-Za-z_0-9]+\s*:\s*\[\s*u8\s*;\s*\d+\s*\]\s*=\s*'
PDX_STR = re.compile(PDX_LET + r'"((?:[^"\\]|\\.)*)"')
PDX_ARR = re.compile(PDX_LET + r'\[')
S_ASCII = re.compile(r'\.(?:ascii|asciz)\s+"((?:[^"\\]|\\.)*)"')
BYTE = re.compile(r'0[xX]([0-9a-fA-F]{2})u8')
# Whole-word OK: without it the golden line `B` would be a prefix of `BLOB SIG OK`.
OK = re.compile(r'(^|[^A-Za-z0-9_])OK([^A-Za-z0-9_]|$)')
ESC = {'n': '\n', 'r': '\r', 't': '\t', '0': '\0', '"': '"', '\\': '\\'}


def norm(lit):
    s = re.sub(r'\\(.)', lambda m: ESC.get(m.group(1), m.group(0)), lit)
    return s.replace('\0', '').replace('\r', '').strip('\n')


def covers(a, m):
    # run-smoke matches substrings, but prefix pairing keeps a golden `INIT OK` from covering every *INIT OK.
    return m.startswith(a) or a.startswith(m)


def read_lines(path):
    with open(path, encoding='utf-8', errors='replace') as f:
        return f.read().splitlines()


def scan_sources(root):
    """{marker: {path:line}} and per-form counts, over src/, tests/ and our own tools/."""
    emitted, forms = {}, {'asciz': 0, 'pdx-str': 0, 'pdx-bytes': 0}

    def add(form, lit, loc):
        if OK.search(lit):
            emitted.setdefault(lit, set()).add(loc)
            forms[form] += 1

    for top in ('src', 'tools', 'tests'):
        for dp, dns, fns in os.walk(os.path.join(root, top)):
            rel_dp = os.path.relpath(dp, root)
            # The compiler and the tools/user satellites track their own fingerprints.
            dns[:] = [d for d in dns if d != 'target'
                      and not (rel_dp == 'tools' and d in ('paideia-as', 'user'))]
            for fn in fns:
                if not fn.endswith(('.S', '.pdx')):
                    continue
                rel = os.path.join(rel_dp, fn)
                lines = read_lines(os.path.join(dp, fn))
                if fn.endswith('.S'):
                    for i, ln in enumerate(lines, 1):
                        for m in S_ASCII.finditer(ln):
                            add('asciz', norm(m.group(1)), f'{rel}:{i}')
                    continue
                i = 0
                while i < len(lines):
                    m = PDX_STR.match(lines[i])
                    if m:
                        add('pdx-str', norm(m.group(1)), f'{rel}:{i + 1}')
                    elif PDX_ARR.match(lines[i]):
                        # Comments are cut first so a `]` inside `//` cannot end the array early.
                        buf, j, depth = [], i, 0
                        while j < len(lines) and j < i + 400:
                            seg = lines[j].split('//')[0]
                            buf.append(seg)
                            depth += seg.count('[') - seg.count(']')
                            if depth <= 0:
                                break
                            j += 1
                        bs = BYTE.findall('\n'.join(buf))
                        if bs:
                            add('pdx-bytes', norm(bytes(int(b, 16) for b in bs).decode('latin-1')),
                                f'{rel}:{i + 1}')
                        i = j
                    i += 1
    return emitted, forms


def loaded_goldens(root):
    """{golden path under tests/: [modes]} from the check column, as run-smoke.sh resolves it."""
    loaded, errs = {}, []
    for n, ln in enumerate(read_lines(os.path.join(root, MODES)), 1):
        if not ln.strip() or ln.startswith('#'):
            continue
        f = ln.split('\t')
        if len(f) != 6:
            errs.append(f'BAD MODE ROW {MODES}:{n}: want six tab-separated columns')
            continue
        if 'seq' in f[1].split(','):
            continue  # its check column names child modes, whose own rows load their goldens
        for g in f[3].split():
            if os.path.isfile(os.path.join(root, 'tests', g)):
                loaded.setdefault(g, []).append(f[0])
            else:
                errs.append(f'MISSING GOLDEN tests/{g} ({MODES}:{n})')
    return loaded, errs


def golden_files(root):
    """Paths under tests/ named like goldens, loaded or not."""
    top = os.path.join(root, 'tests')
    return {os.path.relpath(os.path.join(dp, fn), top) for dp, _, fns in os.walk(top) for fn in fns
            if fn.endswith('.golden') or (fn.startswith('expected-') and fn.endswith('.txt'))}


def scan_goldens(root, loaded):
    """{golden line: {path:line}} for every OK line of a loaded golden. run-smoke.sh asserts every
    non-empty line, so a line starting with `#` is an assertion too; a leading `~` (an unordered
    line) is not part of it."""
    golden = {}
    for g in loaded:
        for i, ln in enumerate(read_lines(os.path.join(root, 'tests', g)), 1):
            ln = ln.rstrip().removeprefix('~')
            if OK.search(ln):
                golden.setdefault(ln, set()).add(f'tests/{g}:{i}')
    return golden


def load_rows(root):
    rows, errs = {k: {} for k in KINDS}, []
    for n, ln in enumerate(read_lines(os.path.join(root, RULES)), 1):
        if not ln.strip() or ln.startswith('#'):
            continue
        f = ln.split('\t')
        if len(f) != 3 or f[0] not in KINDS or not f[1] or not f[2].strip() \
                or len(f[2]) > REASON_MAX or f[1] in rows.get(f[0], {}):
            errs.append(f'BAD ROW {RULES}:{n}: want "kind<TAB>tag<TAB>reason", kind in {KINDS}, '
                        f'a reason of 1..{REASON_MAX} chars, no duplicate')
            continue
        rows[f[0]][f[1]] = f[2]
    return rows, errs


def check(root, min_emitted=MIN_EMITTED, min_asserted=MIN_ASSERTED):
    """Returns (errors, summary line)."""
    rows, errs = load_rows(root)
    loaded, mode_errs = loaded_goldens(root)
    errs += mode_errs
    emitted, forms = scan_sources(root)
    golden = scan_goldens(root, loaded)
    if len(emitted) < min_emitted or len(golden) < min_asserted or 0 in forms.values():
        return errs + [f'VACUOUS SCAN: {len(emitted)} markers (min {min_emitted}), {len(golden)} golden '
                       f'lines in loaded goldens (min {min_asserted}), per form {forms}. A declaration '
                       f'style the regexes miss, or a {MODES} nothing parses, would otherwise pass.'], ''
    files = golden_files(root)
    pair = {**{('unasserted', m): [] for m in emitted}, **{('unemitted', a): [] for a in golden},
            **{('unloaded', g): loaded.get(g, []) for g in files}}
    for m in emitted:
        for a in golden:
            if covers(a, m):
                pair['unasserted', m].append(a)
                pair['unemitted', a].append(m)
    unloaded = {g: {f'tests/{g}'} for g in files}
    sides = {'unasserted': (emitted, 'emitted at', 'assert it in a golden of a mode that reaches it'),
             'unemitted': (golden, 'golden', 'no source emits it; fix the golden or the emitter'),
             'unloaded': (unloaded, 'file', f'no {MODES} row loads it, so it asserts nothing; '
                                            'wire it to a mode or delete it')}
    for kind, (found, where, fix) in sides.items():
        for tag in sorted(found):
            if not pair[kind, tag] and tag not in rows[kind]:
                errs.append(f'{kind.upper()} {tag!r} ({where} {", ".join(sorted(found[tag]))}): '
                            f'{fix}, or add a "{kind}" row to {RULES}.')
        for tag in sorted(rows[kind]):
            if tag not in found:
                errs.append(f'STALE ROW {kind} {tag!r}: no longer in the tree. Delete it.')
            elif pair[kind, tag]:
                errs.append(f'REDUNDANT ROW {kind} {tag!r}: now paired with {min(pair[kind, tag])!r}. '
                            'Delete it so the pairing holds the line, not the exemption.')
    n_un, n_ue, n_ul = (len(rows[k]) for k in KINDS)
    blocked = sorted({m for a in rows['unemitted'] for loc in golden.get(a, ())
                      for m in loaded[loc.split(':')[0][len('tests/'):]]})
    return errs, (f'{len(emitted)} markers ({len(emitted) - n_un} asserted, {n_un} allowlisted); '
                  f'{len(golden)} golden lines in {len(loaded)} loaded goldens ({n_ue} allowlisted '
                  f'without emitter{", so these modes cannot pass: " + " ".join(blocked) if blocked else ""}); '
                  f'{n_ul} allowlisted goldens no mode loads')


# Self-test: one clean fixture tree, then one planted violation per failure mode.
FIXTURE = {
    'src/a.pdx': ('let t_alpha : [u8; 9] = "ALPHA OK\\0";\n'
                  'pub let t_beta : [u8; 11] = "BETA OK n=\\0";\n'
                  'let t_gamma : [u8; 16] = "GAMMA OK slot=1\\0";\n'
                  'let t_zeta : [u8; 8] = "ZETA OK\\0";\n'
                  'let t_delta : [u8; 9] = [ 0x44u8, 0x45u8, 0x4Cu8, 0x54u8, // ] stays a comment\n'
                  '    0x41u8, 0x20u8, 0x4Fu8, 0x4Bu8, 0x00u8 ];\n'),
    'src/b.S': '.asciz "EPS OK\\n"\n.asciz "TAIL OK\\n"\n.asciz "BOOK 1"\n',
    'tests/x.golden': 'B\nALPHA OK\nBETA OK n=7\nGAMMA OK\nDELTA OK\nEPS OK\nGHOST OK\n',
    'tests/r/y.txt': 'TAIL OK x=1\n',  # a mode loads it, so its name does not matter
    'tests/old.golden': 'ALPHA OK\n',
    MODES: '# mode\tprofile\ttimeout\tcheck\tinject\thold\nm_x\t-\t5\tx.golden\t-\t-\n'
           'm_y\tsmp\t5\tr/y.txt\t-\t-\nboth\tseq\t-\tm_x m_y\t-\t-\n',
    RULES: ('# kind\ttag\treason\nunasserted\tZETA OK\tfixture\nunemitted\tGHOST OK\tfixture\n'
            'unloaded\told.golden\tfixture\n'),
}
NEW_ARR = 'let t_new : [u8; 7] = [ 0x4Eu8, 0x45u8, 0x57u8,\n  0x20u8, 0x4Fu8, 0x4Bu8, 0x00u8 ];\n'
CASES = [  # (name, expected error prefix or None for a clean pass, {path: (old, new) or None to delete})
    ('clean fixture', None, {}),
    ('pdx string marker, no golden', 'UNASSERTED', {'src/a.pdx': ('', 'let t_n : [u8; 7] = "NEW OK\\0";\n')}),
    ('pdx byte-array marker, no golden', 'UNASSERTED', {'src/a.pdx': ('', NEW_ARR)}),
    ('.S marker, no golden', 'UNASSERTED', {'src/b.S': ('', '.ascii "NEW OK"\n')}),
    ('tests/ marker, no golden', 'UNASSERTED', {'tests/k/w.pdx': ('', 'let t : [u8; 7] = "NEW OK\\0";\n')}),
    ('tools/ marker, no golden', 'UNASSERTED', {'tools/build/c.S': ('', '.asciz "NEW OK"\n')}),
    ('satellite marker is out of scope', None, {'tools/user/s/a.pdx': ('', 'let t : [u8; 7] = "NEW OK\\0";\n')}),
    ('compiler marker is out of scope', None, {'tools/paideia-as/a.pdx': ('', 'let t : [u8; 7] = "NEW OK\\0";\n')}),
    ('nested user/ dir is in scope', 'UNASSERTED', {'tools/x/user/a.pdx': ('', 'let t : [u8; 7] = "NEW OK\\0";\n')}),
    ('target/ is never scanned', None, {'src/target/a.pdx': ('', 'let t : [u8; 7] = "NEW OK\\0";\n')}),
    ('golden `B` lacks OK, covers nothing', 'UNASSERTED', {'src/b.S': ('', '.asciz "BLOB OK"\n')}),
    ('perturbed golden stops asserting', 'UNASSERTED', {'tests/x.golden': ('GAMMA OK\n', 'GAMMA OKZZ\n')}),
    ('golden line, no emitter', 'UNEMITTED', {'tests/x.golden': ('', 'PHANTOM OK\n')}),
    ('`#` line in a loaded golden is asserted', 'UNEMITTED', {'tests/x.golden': ('', '# NOTE OK\n')}),
    ('marker asserted only in an unloaded golden', 'UNASSERTED',
     {'src/b.S': ('', '.asciz "OLD OK"\n'), 'tests/old.golden': ('', 'OLD OK\n')}),
    ('mode row gone, its golden stops counting', 'UNASSERTED', {MODES: ('m_y\tsmp\t5\tr/y.txt\t-\t-\n', '')}),
    ('second golden of a check column is loaded', None,
     {'src/b.S': ('', '.asciz "TWO OK"\n'), 'tests/r/expected-z.txt': ('', 'TWO OK\n'),
      MODES: ('', 'm_z\t-\t5\tx.golden r/expected-z.txt\t-\t-\n')}),
    ('expected-*.txt no mode loads', 'UNLOADED', {'tests/r/expected-z.txt': ('', 'ALPHA OK\n')}),
    ('check column names a missing golden', 'MISSING GOLDEN', {MODES: ('', 'm_z\t-\t5\tnone.golden\t-\t-\n')}),
    ('mode row with five columns', 'BAD MODE ROW', {MODES: ('', 'm_z\t-\t5\tx.golden\t-\n')}),
    ('unasserted row, emitter gone', 'STALE ROW', {'src/a.pdx': ('let t_zeta : [u8; 8] = "ZETA OK\\0";\n', '')}),
    ('unasserted row, now asserted', 'REDUNDANT ROW', {'tests/x.golden': ('', 'ZETA OK\n')}),
    ('unemitted row, golden line gone', 'STALE ROW', {'tests/x.golden': ('GHOST OK\n', '')}),
    ('unemitted row, now emitted', 'REDUNDANT ROW', {'src/b.S': ('', '.asciz "GHOST OK"\n')}),
    ('unemitted row, line only in an unloaded golden', 'STALE ROW',
     {'tests/x.golden': ('GHOST OK\n', ''), 'tests/old.golden': ('', 'GHOST OK\n')}),
    ('unloaded row, golden deleted', 'STALE ROW', {'tests/old.golden': None}),
    ('unloaded row, a mode now loads it', 'REDUNDANT ROW', {MODES: ('', 'm_o\t-\t5\told.golden\t-\t-\n')}),
    ('row without reason', 'BAD ROW', {RULES: ('', 'unasserted\tNEW OK\t\n')}),
    ('row with an extra column', 'BAD ROW', {RULES: ('', 'unasserted\tNEW OK\tx\ty\n')}),
    ('row with an over-long reason', 'BAD ROW', {RULES: ('', 'unasserted\tNEW OK\t' + 'x' * (REASON_MAX + 1) + '\n')}),
    ('row with unknown kind', 'BAD ROW', {RULES: ('', 'ignored\tNEW OK\tx\n')}),
    ('duplicate row', 'BAD ROW', {RULES: ('', 'unasserted\tZETA OK\tagain\n')}),
    ('byte-array form stops matching', 'VACUOUS', {'src/a.pdx': ('let t_delta : [u8; 9] = [', 'let t_delta = [')}),
    ('.S form stops matching', 'VACUOUS', {'src/b.S': ('.asciz', '.byte')}),
    ('modes.tsv stops parsing', 'VACUOUS', {MODES: ('\t', ' ')}),
    ('few markers trips the default minimum', 'VACUOUS', {'#defaults': ('', '')}),
]


def self_test(verbose):
    failures = []
    for name, want, edits in CASES:
        files = dict(FIXTURE)
        floor = {} if edits.pop('#defaults', None) else {'min_emitted': 5, 'min_asserted': 5}
        for path, edit in edits.items():
            if edit is None:
                del files[path]
                continue
            old, new = edit
            body = files.get(path, '')
            files[path] = body.replace(old, new) if old else body + new
        with tempfile.TemporaryDirectory() as tmp:
            for path, body in files.items():
                os.makedirs(os.path.dirname(os.path.join(tmp, path)), exist_ok=True)
                with open(os.path.join(tmp, path), 'w', encoding='utf-8') as f:
                    f.write(body)
            errs, _ = check(tmp, **floor)
        ok = not errs if want is None else any(e.startswith(want) for e in errs)
        if verbose or not ok:
            print(f'  {"ok  " if ok else "FAIL"} {name}: expected {want or "pass"}, '
                  f'got {errs[0][:90] if errs else "pass"}', file=sys.stdout if ok else sys.stderr)
        if not ok:
            failures.append(name)
    return failures


def main(argv):
    only_self = '--self-test' in argv
    failures = self_test(verbose=only_self)
    if failures:
        print(f'[fingerprint-coverage] SELF-TEST FAILED ({len(failures)}): the checker no longer '
              'catches what it exists to catch.', file=sys.stderr)
        return 1
    if only_self:
        print(f'[fingerprint-coverage] self-test PASS ({len(CASES)} cases)')
        return 0
    root = subprocess.run(['git', 'rev-parse', '--show-toplevel'], capture_output=True, text=True,
                          check=True, cwd=os.path.dirname(os.path.abspath(__file__))).stdout.strip()
    errs, summary = check(root)
    for e in errs:
        print(f'[fingerprint-coverage] {e}', file=sys.stderr)
    if errs:
        print(f'[fingerprint-coverage] FAIL: {len(errs)} problem(s)', file=sys.stderr)
        return 1
    print(f'[fingerprint-coverage] PASS: {summary}')
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
