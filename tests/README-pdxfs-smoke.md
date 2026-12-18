# PdxFS shell fixtures

Each directory under `tests/fixtures/pdxfs/` pins one mount.pdxfs / umount.pdxfs behaviour
end to end: the shell runs `cmdline.txt` and the serial log must contain `expected.golden`.

| File | Contents |
|---|---|
| `desc.txt` | one line: what the fixture pins |
| `cmdline.txt` | shell stdin, `printf %b` escapes, ending `exit\n` |
| `expected.golden` | ordered substrings the serial log must contain |
| `blocked.txt` | instead of `expected.golden`: the gap that blocks the fixture |

A fixture with a golden runs as one `shell` row in `tools/smoke/modes.tsv` (`pdxfs_*`);
the `pdxfs_fixtures` row runs them all: `bash tools/run-smoke.sh pdxfs_fixtures`.
Blocked fixtures have no row until their gap closes.

## Adding a fixture

1. Create the directory with `desc.txt`, `cmdline.txt` and `expected.golden`.
2. Add a row: copy a `pdxfs_*` row, point `inject` at `@fixtures/pdxfs/NN-name/cmdline.txt`
   and `check` at its golden, and add the mode to `pdxfs_fixtures`.
3. `bash tools/run-smoke.sh --lint`, then boot the mode.

Goldens open with `SHELL START` (input is injected only after it) and close with `REAPED`
(init reaping the shell), so a shell that dies mid-script cannot pass.
Pin `result_code: <SYMBOL>` for error arms; the symbols are the tools' public contract.
`/tmp` and `/system` are seeded and `/mnt` is not; paths under `/system` hit the elevate refusal.
