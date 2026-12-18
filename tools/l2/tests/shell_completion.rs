//! R228.M2-M8: libpdx-pds-parser tab completion (completion_*.pdx, line_editor.pdx TAB) against
//! fixture registries, a fixture TypedGraph walker and a fixture clock. The engine keeps its state in
//! `.bss`, so every test holds LOCK.
use proptest::prelude::*;
use std::sync::atomic::{AtomicU64, Ordering::SeqCst};
use std::sync::{Mutex, MutexGuard, Once};
use std::time::{Duration, Instant};

extern "sysv64" {
    fn _cfz_score(pat: *const u8, m: u64, cand: *const u8, n: u64) -> u64;
    fn _cfz_rank_key(score: u64, len: u64, idx: u64) -> u64;
    fn _cfz_key_index(key: u64) -> u64;
    fn _cfz_sort_desc(keys: *mut u64, n: u64);
    fn _cch_init();
    fn _cch_stat(which: u64) -> u64;
    fn _cch_key(salt: u64, ctx: *const u8, ctx_len: u64, pfx: *const u8, pfx_len: u64) -> u64;
    fn _cch_lookup(key: u64, now_ms: u64, out: *mut u8, max_items: u64) -> u64;
    fn _cch_insert(key: u64, now_ms: u64, items: *const u8, n: u64, truncated: u64);
    fn _cpl_init();
    fn _cpl_set_clock(f: u64);
    fn _cpl_stat(which: u64) -> u64;
    fn _cpl_offer(kind: u64, vtype: u64, aux: u64, attr: u64, text: *const u8, len: u64);
    static _cpl_cands: [u8; 8192];
    static _cpl_n_cand: u64;
    static _cpl_dropped: u64;
    fn _cpl_classify(line: *const u8, len: u64, cursor: u64, req: *mut u8, cap: u64) -> u64;
    fn _cpl_request(req: *const u8, resp: *mut u8, resp_cap: u64, items: *mut u8, items_cap: u64) -> u64;
    fn _cpl_complete_line(line: *const u8, len: u64, cursor: u64, resp: *mut u8, items: *mut u8, cap: u64) -> u64;
    fn _cps_reset();
    fn _cps_bind(name: *const u8, len: u64, flags: *const u8, n_flags: u64, out_schema: *const u8) -> u64;
    fn _cmdreg_register(scope: u64, name: *const u8, len: u64, cs_body: u64, functor: u64) -> u64;
    fn _pt_init();
    fn _pt_register(name: *const u8, len: u64, arity: u64, types: *const u8, flags: u64) -> u64;
    fn _tg_init();
    fn _tg_register_walker(f: u64) -> u64;
    fn _afs_parse_flag_spec_body(src: *const u8, len: u64, out: *mut u8, cap: u64) -> u64;
    fn _ss_parse_body(src: *const u8, len: u64, inp: *mut u8, in_cap: u64, out: *mut u8, out_cap: u64) -> u64;
    fn _le_init();
    fn _le_reset();
    fn _le_insert_bytes(p: *const u8, n: u64) -> u64;
    fn _le_dispatch_key(key: u64) -> u64;
    fn _le_get_buffer(out: *mut u8, cap: u64) -> u64;
}

const CP_OK: u64 = 0;
const CP_ERR_SOURCE_UNAVAIL: u64 = 0x2F04;
const CP_NO_CONTEXT: u64 = 0x2F05;
const ITEM_COMMAND: u8 = 1;
const ITEM_FILE: u8 = 2;
const ITEM_FIELD: u8 = 3;
const ITEM_PREDICATE: u8 = 4;
const ITEM_FLAG: u8 = 5;
const ITEM_DIR: u8 = 6;
const ATTR_PREFIX: u8 = 1;
const ATTR_USER: u8 = 2;
const REQ_NO_CACHE: u16 = 1;
const ST_SOURCE_RUNS: u64 = 1;
const ST_OFFERS: u64 = 2;
const CCH_HITS: u64 = 0;
const CCH_EVICTS: u64 = 3;
const CCH_EXPIRES: u64 = 4;
const SS_STR: u8 = 3;
const SS_U64: u8 = 1;
const SS_PATH: u8 = 8;
const SS_TSC: u8 = 6;
const LE_OK: u64 = 0;
const LE_ERR_BUF_FULL: u64 = 0x5400;
const LE_COMPLETIONS: u64 = 0x5407;
const LE_NO_COMPLETION: u64 = 0x5408;

type Walker = extern "sysv64" fn(*const u8, *mut u8, u64) -> u64;
type Clock = extern "sysv64" fn() -> u64;

static LOCK: Mutex<()> = Mutex::new(());
static SEED: Once = Once::new();
static WALKS: AtomicU64 = AtomicU64::new(0);
static CLOCK_MS: AtomicU64 = AtomicU64::new(0);

// Parsed signature bodies outlive every test: the companion index stores raw pointers into them.
struct Sigs {
    find_flags: Vec<u8>,
    find_out: Vec<u8>,
    ls_flags: Vec<u8>,
    ls_out: Vec<u8>,
}
static mut SIGS: Option<Sigs> = None;

const SYSTEM_COMMANDS: &[&str] = &["find", "ls", "cat", "select", "where", "sort", "mkdir", "file_info", "describe"];
const USER_COMMANDS: &[&str] = &["lsblk"];

/// Fixture FS for the walker, keyed by the anchor _cps_paths builds.
fn children(anchor: &str) -> Vec<(String, u8)> {
    let d = |s: &str| (s.to_string(), 2u8);
    let f = |s: &str| (s.to_string(), 1u8);
    match anchor {
        "/" => vec![d("etc"), d("bin"), d("home"), f("init"), f("a_name_longer_than_the_36_byte_inline_prefix")],
        "/etc" => vec![f("passwd"), d("pam.d"), f("hosts"), f("profile")],
        "." => vec![f("README"), d("src"), f("notes.txt")],
        "/big" => (0..64).map(|i| (format!("entry_{i:02}"), if i % 4 == 0 { 2 } else { 1 })).collect(),
        _ => vec![],
    }
}

/// TypedGraph walker over `children`, emitting the TG_FACT_OFF_* payload the kernel FS walker emits.
extern "sysv64" fn fixture_walker(q: *const u8, out: *mut u8, cap: u64) -> u64 {
    WALKS.fetch_add(1, SeqCst);
    let inline = unsafe { std::slice::from_raw_parts(q.add(16), 16) };
    let end = inline.iter().position(|&b| b == 0).unwrap_or(16);
    let anchor = std::str::from_utf8(&inline[..end]).unwrap_or("");
    let kids = children(anchor);
    let n = kids.len().min(cap as usize / 64);
    for (i, (name, tag)) in kids.iter().take(n).enumerate() {
        let fact = unsafe { std::slice::from_raw_parts_mut(out.add(i * 64), 64) };
        fact.fill(0);
        fact[0..4].copy_from_slice(&0x5443_4644u32.to_le_bytes());
        fact[4..8].copy_from_slice(&0x0002_FFF0u32.to_le_bytes());
        fact[16] = SS_PATH;
        fact[17] = *tag;
        fact[22] = SS_PATH;
        fact[23] = name.len() as u8;
        let inline = name.len().min(36);
        fact[28..28 + inline].copy_from_slice(&name.as_bytes()[..inline]);
    }
    (n as u64) << 32
}

extern "sysv64" fn fixture_clock() -> u64 {
    CLOCK_MS.load(SeqCst)
}

fn parse_flags(src: &str) -> Vec<u8> {
    let mut out = vec![0u8; 32 * 32];
    let r = unsafe { _afs_parse_flag_spec_body(src.as_ptr(), src.len() as u64, out.as_mut_ptr(), out.len() as u64) };
    assert_eq!(r & 0xFFFF_FFFF, 0, "flag spec {src:?}: status {r:#x}");
    out.truncate((r >> 32) as usize);
    out
}

fn parse_out_schema(src: &str) -> Vec<u8> {
    let (mut inp, mut out) = (vec![0u8; 528], vec![0u8; 528]);
    let r = unsafe {
        _ss_parse_body(src.as_ptr(), src.len() as u64, inp.as_mut_ptr(), 528, out.as_mut_ptr(), 528)
    };
    assert_eq!(r, 0, "schema {src:?}");
    out
}

/// Seeds the registries once (CmdRegistry and PredicateTypes never forget) and resets the engine,
/// cache, companion index, walker and clock for every test.
fn setup() -> MutexGuard<'static, ()> {
    let guard = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    SEED.call_once(|| unsafe {
        for c in SYSTEM_COMMANDS {
            assert_eq!(_cmdreg_register(0, c.as_ptr(), c.len() as u64, 0, 0), 0);
        }
        for c in USER_COMMANDS {
            assert_eq!(_cmdreg_register(1, c.as_ptr(), c.len() as u64, 0, 0), 0);
        }
        _pt_init();
        let preds: &[(&str, &[u8], u64)] = &[
            ("file", &[SS_PATH, SS_STR, SS_U64], 0),
            ("filter", &[10, 10], 1),
            ("parent", &[SS_PATH, SS_PATH], 1),
            ("child_of", &[SS_PATH, SS_PATH], 0),
            ("has_type", &[SS_PATH, SS_STR], 0),
            ("ancestor", &[SS_PATH, SS_PATH], 1),
        ];
        for (name, types, flags) in preds {
            let r = _pt_register(name.as_ptr(), name.len() as u64, types.len() as u64, types.as_ptr(), *flags);
            assert_eq!(r, 0, "{name}");
        }
        SIGS = Some(Sigs {
            find_flags: parse_flags(
                "flag: --name, -n : str\nflag: --type, -t : str\nflag: --size : u64\nflag: --follow, -L\nflag: --max-depth : u64\n",
            ),
            find_out: parse_out_schema("path: path -> name: str, size: u64, path: path, mtime: tsc, ext: str"),
            ls_flags: parse_flags("flag: --all, -a\nflag: --long, -l\n"),
            ls_out: parse_out_schema("path: path -> name: str, size: u64, kind: str"),
        });
    });
    unsafe {
        _cpl_init();
        _cps_reset();
        let s = (*std::ptr::addr_of!(SIGS)).as_ref().unwrap();
        bind("find", &s.find_flags, &s.find_out);
        bind("ls", &s.ls_flags, &s.ls_out);
        _tg_init();
        assert_eq!(_tg_register_walker(fixture_walker as Walker as u64), 0);
        CLOCK_MS.store(0, SeqCst);
        _cpl_set_clock(fixture_clock as Clock as u64);
    }
    guard
}

fn bind(name: &str, flags: &[u8], out: &[u8]) {
    let r = unsafe { _cps_bind(name.as_ptr(), name.len() as u64, flags.as_ptr(), flags.len() as u64 / 32, out.as_ptr()) };
    assert_eq!(r, 0, "bind {name}");
}

#[derive(Debug, Clone, PartialEq)]
struct Item {
    kind: u8,
    vtype: u8,
    attr: u8,
    score: u16,
    aux: u16,
    text: String,
}

fn decode(items: &[u8], n: usize) -> Vec<Item> {
    (0..n)
        .map(|i| {
            let it = &items[i * 64..i * 64 + 64];
            Item {
                kind: it[0],
                vtype: it[2],
                attr: it[3],
                score: u16::from_le_bytes([it[4], it[5]]),
                aux: u16::from_le_bytes([it[6], it[7]]),
                text: String::from_utf8_lossy(&it[8..8 + it[1] as usize]).into_owned(),
            }
        })
        .collect()
}

struct Answer {
    status: u64,
    items: Vec<Item>,
    truncated: u16,
    replace: (u16, u16),
}

impl Answer {
    fn texts(&self) -> Vec<&str> {
        self.items.iter().map(|i| i.text.as_str()).collect()
    }
}

fn complete(line: &str) -> Answer {
    let mut resp = [0u8; 128];
    let mut items = vec![0u8; 2048];
    let r = unsafe {
        _cpl_complete_line(line.as_ptr(), line.len() as u64, line.len() as u64, resp.as_mut_ptr(), items.as_mut_ptr(), 2048)
    };
    let status = r & 0xFFFF_FFFF;
    let n = (r >> 32) as usize;
    assert_eq!(u32::from_le_bytes(resp[16..20].try_into().unwrap()) as u64, status, "{line:?}");
    assert_eq!(u16::from_le_bytes([resp[4], resp[5]]) as usize, n, "{line:?}");
    Answer {
        status,
        items: decode(&items, n),
        truncated: u16::from_le_bytes([resp[6], resp[7]]),
        replace: (u16::from_le_bytes([resp[20], resp[21]]), u16::from_le_bytes([resp[22], resp[23]])),
    }
}

/// A classified request with extra flags, for the cache and latency paths.
fn request(line: &str, flags: u16) -> (u64, Vec<Item>) {
    let mut req = vec![0u8; 640];
    let st = unsafe { _cpl_classify(line.as_ptr(), line.len() as u64, line.len() as u64, req.as_mut_ptr(), 640) };
    assert_eq!(st, CP_OK, "{line:?}");
    req[24..26].copy_from_slice(&flags.to_le_bytes());
    let mut resp = [0u8; 128];
    let mut items = vec![0u8; 2048];
    let r = unsafe { _cpl_request(req.as_ptr(), resp.as_mut_ptr(), 128, items.as_mut_ptr(), 2048) };
    (r & 0xFFFF_FFFF, decode(&items, (r >> 32) as usize))
}

/// Types `line` into the line editor, presses TAB, returns (status, buffer).
fn tab(line: &str) -> (u64, String) {
    unsafe {
        _le_init();
        _le_reset();
        if !line.is_empty() {
            assert_eq!(_le_insert_bytes(line.as_ptr(), line.len() as u64), 0);
        }
        let st = _le_dispatch_key(0x09);
        let mut out = vec![0u8; 4096];
        let r = _le_get_buffer(out.as_mut_ptr(), 4096);
        out.truncate((r >> 32) as usize);
        (st, String::from_utf8(out).unwrap())
    }
}

// ---- M2 (#2712): command names and flags.

#[test]
fn m2_command_prefix_ranks_find_first() {
    let _g = setup();
    let a = complete("fin");
    assert_eq!(a.status, CP_OK);
    assert_eq!(a.texts(), ["find", "file_info"]);
    assert_eq!(a.items[0].kind, ITEM_COMMAND);
    assert_eq!(a.items[0].attr & ATTR_PREFIX, ATTR_PREFIX);
    assert_eq!(a.items[1].attr & ATTR_PREFIX, 0, "file_info is a fuzzy, non-prefix hit");
    assert_eq!(a.replace, (0, 3));
}

#[test]
fn m2_tab_completes_fin_to_find() {
    let _g = setup();
    assert_eq!(tab("fin"), (LE_OK, "find ".to_string()));
}

#[test]
fn m2_flags_carry_types() {
    let _g = setup();
    let a = complete("find --");
    assert_eq!(a.status, CP_OK);
    let got: Vec<(&str, u8, u8, u16)> =
        a.items.iter().map(|i| (i.text.as_str(), i.kind, i.vtype, i.aux)).collect();
    assert_eq!(
        got,
        [
            ("--name", ITEM_FLAG, SS_STR, b'n' as u16),
            ("--type", ITEM_FLAG, SS_STR, b't' as u16),
            ("--size", ITEM_FLAG, SS_U64, 0),
            ("--follow", ITEM_FLAG, 0, b'L' as u16),
            ("--max-depth", ITEM_FLAG, SS_U64, 0),
        ]
    );
    assert_eq!(complete("find . --na").texts(), ["--name"]);
    assert_eq!(complete("ls -").texts(), ["--all", "--long"]);
    assert_eq!(complete("cat --").items.len(), 0, "no signature bound");
}

#[test]
fn m2_user_scope_and_empty_prefix() {
    let _g = setup();
    let a = complete("lsb");
    assert_eq!(a.texts(), ["lsblk"]);
    assert_eq!(a.items[0].attr & ATTR_USER, ATTR_USER);
    let all = complete("");
    assert_eq!(all.items.len(), SYSTEM_COMMANDS.len() + USER_COMMANDS.len());
    assert!(all.items.iter().all(|i| i.kind == ITEM_COMMAND));
    let lens: Vec<usize> = all.items.iter().map(|i| i.text.len()).collect();
    assert!(lens.windows(2).all(|w| w[0] <= w[1]), "equal scores rank shorter first: {:?}", all.texts());
}

// ---- M3 (#2713): paths through the TypedGraph walker.

#[test]
fn m3_paths_distinguish_dirs() {
    let _g = setup();
    let a = complete("ls /et");
    assert_eq!(a.texts(), ["etc"]);
    assert_eq!((a.items[0].kind, a.items[0].vtype), (ITEM_DIR, SS_PATH));
    assert_eq!(a.replace, (4, 2));
    let b = complete("ls /etc/pas");
    assert_eq!(b.texts(), ["passwd"]);
    assert_eq!(b.items[0].kind, ITEM_FILE);
    assert_eq!(b.replace, (8, 3));
    assert_eq!(complete("cat ./RE").texts(), ["README"]);
    assert_eq!(complete("ls /a_").items.len(), 0, "a name past the inline prefix cannot be completed");
    let cwd = complete("cat ");
    assert_eq!(cwd.texts(), ["src", "README", "notes.txt"]);
}

#[test]
fn m3_tab_walks_down_the_tree() {
    let _g = setup();
    assert_eq!(tab("ls /et"), (LE_OK, "ls /etc/".to_string()));
    assert_eq!(tab("ls /etc/pas"), (LE_OK, "ls /etc/passwd ".to_string()));
}

#[test]
fn m3_no_walker_is_source_unavailable() {
    let _g = setup();
    unsafe { _tg_init() };
    assert_eq!(complete("ls /et").status, CP_ERR_SOURCE_UNAVAIL);
}

// ---- M4 (#2714): record fields of the incoming stream.

#[test]
fn m4_fields_of_upstream_stage() {
    let _g = setup();
    let a = complete("find . | select nam");
    assert_eq!(a.texts(), ["name"]);
    assert_eq!((a.items[0].kind, a.items[0].vtype), (ITEM_FIELD, SS_STR));
    assert_eq!(complete("find . | where x > 1 | sort mt").texts(), ["mtime"]);
    assert_eq!(complete("ls | select k").texts(), ["kind"]);
    assert_eq!(complete("cat x | select n").items.len(), 0, "cat declares no output schema");
    let all = complete("find . | select ");
    let mut types: Vec<(&str, u8)> = all.items.iter().map(|i| (i.text.as_str(), i.vtype)).collect();
    types.sort();
    assert_eq!(types, [("ext", SS_STR), ("mtime", SS_TSC), ("name", SS_STR), ("path", SS_PATH), ("size", SS_U64)]);
}

#[test]
fn m4_tab_completes_field() {
    let _g = setup();
    assert_eq!(tab("find . | select nam"), (LE_OK, "find . | select name ".to_string()));
}

// ---- M5 (#2715): Datalog predicates.

#[test]
fn m5_predicates_inside_datalog() {
    let _g = setup();
    let a = complete("datalog { fi");
    assert_eq!(a.texts(), ["file", "filter"]);
    assert!(a.items.iter().all(|i| i.kind == ITEM_PREDICATE));
    assert_eq!((a.items[0].aux, a.items[0].attr & ATTR_USER), (3, 0));
    assert_eq!((a.items[1].aux, a.items[1].attr & ATTR_USER), (2, ATTR_USER));
    assert_eq!(complete("datalog { parent(?a, ?b) :- anc").texts(), ["ancestor"]);
    assert_eq!(complete("datalog { file(?p, ?").status, CP_NO_CONTEXT);
    assert_eq!(complete("x | datalog { ch").texts(), ["child_of"]);
    assert_eq!(complete("datalog { file(?a) } | sel").texts(), ["select"], "closed block");
}

#[test]
fn m5_tab_extends_common_prefix() {
    let _g = setup();
    assert_eq!(tab("datalog { fi"), (LE_COMPLETIONS, "datalog { fil".to_string()));
    assert_eq!(tab("find --"), (LE_COMPLETIONS, "find --".to_string()));
    assert_eq!(tab("zzz"), (LE_NO_COMPLETION, "zzz".to_string()));
    assert_eq!(tab("datalog { anc"), (LE_OK, "datalog { ancestor(".to_string()));
}

#[test]
fn quoted_text_has_no_completion() {
    let _g = setup();
    assert_eq!(complete("find . --name \"fo").status, CP_NO_CONTEXT);
}

// ---- M6 (#2716): fuzzy scoring and rank order.

fn fold(b: u8) -> u8 {
    b.to_ascii_lowercase()
}

/// Reference scorer (design/shell/completion-protocol.md §7).
fn ref_score(p: &[u8], c: &[u8]) -> u64 {
    let (m, n) = (p.len(), c.len());
    if m == 0 {
        return (1 << 32) | 1;
    }
    if m > n {
        return 0;
    }
    let (mut j, mut end) = (0, 0);
    for (i, &b) in c.iter().enumerate() {
        if fold(b) == fold(p[j]) {
            j += 1;
            if j == m {
                end = i + 1;
                break;
            }
        }
    }
    if j < m {
        return 0;
    }
    let (mut j, mut i) = (m, end);
    let start = loop {
        i -= 1;
        if fold(c[i]) == fold(p[j - 1]) {
            j -= 1;
            if j == 0 {
                break i;
            }
        }
    };
    let (mut score, mut k, mut prev) = (0i64, 0usize, false);
    for i in start..end {
        if k < m && fold(c[i]) == fold(p[k]) {
            let boundary = i == 0
                || matches!(c[i - 1], b'_' | b'-' | b'.' | b'/' | b' ')
                || (c[i - 1].is_ascii_lowercase() && c[i].is_ascii_uppercase());
            let mut bonus = if boundary { 8 } else { 0 };
            if k == 0 {
                bonus *= 2;
            }
            score += 16 + bonus + if prev { 4 } else { 0 };
            prev = true;
            k += 1;
        } else {
            score -= if prev { 3 } else { 1 };
            prev = false;
        }
    }
    let prefix = c[..m] == *p;
    if prefix {
        score += 32;
    }
    ((prefix as u64) << 32) | score.max(1) as u64
}

fn pdx_score(p: &str, c: &str) -> u64 {
    unsafe { _cfz_score(p.as_ptr(), p.len() as u64, c.as_ptr(), c.len() as u64) }
}

/// Ranks candidates through the pdx key/sort/index path.
fn pdx_rank<'a>(p: &str, cands: &[&'a str]) -> Vec<&'a str> {
    let mut keys: Vec<u64> = cands
        .iter()
        .enumerate()
        .filter_map(|(i, c)| {
            let s = pdx_score(p, c) & 0xFFFF_FFFF;
            (s != 0).then(|| unsafe { _cfz_rank_key(s, c.len() as u64, i as u64) })
        })
        .collect();
    unsafe { _cfz_sort_desc(keys.as_mut_ptr(), keys.len() as u64) };
    keys.iter().map(|&k| cands[unsafe { _cfz_key_index(k) } as usize]).collect()
}

const CORPUS: &[&str] = &[
    "find", "file_info", "filter", "fingerprint", "ls", "lsblk", "list_files", "select", "sort", "set_env",
    "describe", "datalog", "mkdir", "make_dir", "cat", "concat", "where", "write_file", "FileSchema",
    "fs_tree", "readFile", "read", "dir-list", "net.config",
];

/// 20 fuzzy inputs over CORPUS; expected rankings computed by a Python port of the §7 rules.
const GOLDEN: &[(&str, &[&str])] = &[
    ("fi", &["find", "filter", "file_info", "fingerprint", "readFile", "list_files", "write_file", "FileSchema", "net.config"]),
    ("fin", &["find", "fingerprint", "file_info"]),
    ("ls", &["ls", "lsblk", "dir-list", "list_files", "FileSchema"]),
    ("lf", &["list_files", "file_info"]),
    ("sel", &["select"]),
    ("st", &["set_env", "sort", "select", "fs_tree", "dir-list", "list_files"]),
    ("mk", &["mkdir", "make_dir"]),
    ("md", &["make_dir", "mkdir"]),
    ("cat", &["cat", "concat"]),
    ("wf", &["write_file"]),
    ("rf", &["readFile", "write_file"]),
    ("fs", &["fs_tree", "FileSchema", "list_files"]),
    ("dl", &["dir-list", "datalog", "readFile"]),
    ("nc", &["net.config", "concat"]),
    ("de", &["describe", "readFile"]),
    ("tree", &["fs_tree"]),
    ("FILE", &["readFile", "file_info", "list_files", "write_file", "FileSchema", "filter"]),
    ("xyz", &[]),
    ("", &["ls", "cat", "find", "sort", "read", "lsblk", "mkdir", "where", "filter", "select", "concat", "set_env", "datalog", "fs_tree", "describe", "make_dir", "readFile", "dir-list", "file_info", "list_files", "write_file", "FileSchema", "net.config", "fingerprint"]),
    ("ri", &["readFile", "describe", "write_file", "fingerprint", "dir-list"]),
];

#[test]
fn m6_golden_ranking() {
    let _g = setup();
    assert_eq!(GOLDEN.len(), 20);
    for (p, want) in GOLDEN {
        assert_eq!(pdx_rank(p, CORPUS), *want, "pattern {p:?}");
    }
}

#[test]
fn m6_ranking_is_stable_under_reruns() {
    let _g = setup();
    for (p, _) in GOLDEN {
        assert_eq!(pdx_rank(p, CORPUS), pdx_rank(p, CORPUS));
    }
}

fn word() -> impl Strategy<Value = String> {
    proptest::collection::vec(proptest::sample::select(b"abcAB_-./ x".to_vec()), 0..24)
        .prop_map(|v| String::from_utf8(v).unwrap())
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(4000))]
    #[test]
    fn m6_score_matches_reference(p in word(), c in word()) {
        let _g = LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let c = &c[..c.len().min(56)];
        let p = &p[..p.len().min(8)];
        prop_assert_eq!(pdx_score(p, c), ref_score(p.as_bytes(), c.as_bytes()), "p={:?} c={:?}", p, c);
    }

    #[test]
    fn m6_rank_matches_reference(p in word(), cands in proptest::collection::vec(word(), 0..40)) {
        let _g = LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let p = &p[..p.len().min(4)];
        let cands: Vec<&str> = cands.iter().map(|c| &c[..c.len().min(56)]).collect();
        let mut want: Vec<(u64, usize, usize)> = cands.iter().enumerate()
            .filter_map(|(i, c)| { let s = ref_score(p.as_bytes(), c.as_bytes()) & 0xFFFF_FFFF; (s != 0).then_some((s, c.len(), i)) })
            .collect();
        want.sort_by(|a, b| b.0.cmp(&a.0).then(a.1.cmp(&b.1)).then(a.2.cmp(&b.2)));
        let want: Vec<&str> = want.iter().map(|w| cands[w.2]).collect();
        prop_assert_eq!(pdx_rank(p, &cands), want);
    }
}

// ---- M7 (#2717): cache, LRU eviction, TTL.

#[test]
fn m7_repeat_is_served_without_source_work() {
    let _g = setup();
    let first = complete("ls /etc/");
    let (walks, runs, offers, hits) =
        (WALKS.load(SeqCst), unsafe { _cpl_stat(ST_SOURCE_RUNS) }, unsafe { _cpl_stat(ST_OFFERS) }, unsafe { _cch_stat(CCH_HITS) });
    let second = complete("ls /etc/");
    assert_eq!(first.items, second.items);
    assert_eq!(WALKS.load(SeqCst), walks, "a hit walks nothing");
    assert_eq!(unsafe { _cpl_stat(ST_SOURCE_RUNS) }, runs);
    assert_eq!(unsafe { _cpl_stat(ST_OFFERS) }, offers);
    assert_eq!(unsafe { _cch_stat(CCH_HITS) }, hits + 1);
}

fn median(mut v: Vec<Duration>) -> Duration {
    v.sort();
    v[v.len() / 2]
}

/// Median cost of one `_cpl_request` over a pre-classified request (no harness allocation timed).
fn time_request(req: &mut [u8], flags: u16, runs: usize) -> Duration {
    req[24..26].copy_from_slice(&flags.to_le_bytes());
    let (mut resp, mut items) = ([0u8; 128], vec![0u8; 2048]);
    median(
        (0..runs)
            .map(|_| {
                let t = Instant::now();
                let r = unsafe { _cpl_request(req.as_ptr(), resp.as_mut_ptr(), 128, items.as_mut_ptr(), 2048) };
                let d = t.elapsed();
                assert_eq!(r >> 32, 32);
                d
            })
            .collect(),
    )
}

#[test]
fn m7_hit_cost_against_miss_cost() {
    let _g = setup();
    let line = "ls /big/";
    let mut req = vec![0u8; 640];
    assert_eq!(unsafe { _cpl_classify(line.as_ptr(), 8, 8, req.as_mut_ptr(), 640) }, CP_OK);
    let miss = time_request(&mut req, REQ_NO_CACHE, 501);
    time_request(&mut req, 0, 1);
    let hit = time_request(&mut req, 0, 501);
    let ratio = miss.as_nanos() as f64 / hit.as_nanos().max(1) as f64;
    eprintln!("completion cache: miss {miss:?} hit {hit:?} ratio {ratio:.1}x (64-entry directory)");
    // A host miss walks an in-memory fixture; the structural guarantee is the zero-source-work test above.
    assert!(ratio >= 10.0, "miss {miss:?} hit {hit:?}");
}

#[test]
fn m7_ttl_expires_after_60s() {
    let _g = setup();
    complete("ls /et");
    let walks = WALKS.load(SeqCst);
    CLOCK_MS.store(59_999, SeqCst);
    complete("ls /et");
    assert_eq!(WALKS.load(SeqCst), walks, "fresh at 59.999 s");
    CLOCK_MS.store(60_000, SeqCst);
    complete("ls /et");
    assert_eq!(WALKS.load(SeqCst), walks + 1, "expired at 60 s");
    assert_eq!(unsafe { _cch_stat(CCH_EXPIRES) }, 1);
}

#[test]
fn m7_lru_evicts_least_recent() {
    let _g = setup();
    let item = [0u8; 64];
    let key = |i: u64| unsafe { _cch_key(i, std::ptr::null(), 0, std::ptr::null(), 0) };
    let mut out = [0u8; 64];
    for i in 0..16 {
        unsafe { _cch_insert(key(i), 0, item.as_ptr(), 1, 0) };
    }
    assert_eq!(unsafe { _cch_lookup(key(0), 0, out.as_mut_ptr(), 1) } & 1, 1);
    unsafe { _cch_insert(key(16), 0, item.as_ptr(), 1, 0) };
    assert_eq!(unsafe { _cch_stat(CCH_EVICTS) }, 1);
    assert_eq!(unsafe { _cch_lookup(key(1), 0, out.as_mut_ptr(), 1) }, 0, "slot 1 was least recent");
    assert_eq!(unsafe { _cch_lookup(key(0), 0, out.as_mut_ptr(), 1) } & 1, 1, "slot 0 was refreshed");
    assert_eq!(unsafe { _cch_lookup(key(16), 0, out.as_mut_ptr(), 1) } & 1, 1);
}

#[test]
fn m7_rebinding_a_signature_flushes() {
    let _g = setup();
    assert_eq!(complete("ls -").items.len(), 2);
    let s = unsafe { (*std::ptr::addr_of!(SIGS)).as_ref().unwrap() };
    bind("ls", &s.find_flags, &s.ls_out);
    assert_eq!(complete("ls -").items.len(), 5);
}

#[test]
fn truncation_caps_at_32_items() {
    let _g = setup();
    let a = complete("ls /big/");
    assert_eq!((a.items.len(), a.truncated), (32, 1));
    let dirs = a.items.iter().filter(|i| i.kind == ITEM_DIR).count();
    assert!(dirs > 0);
}

// ---- M8 (#2718): latency budget, semantic-shell.md §14.

/// Every source, cold (cache bypassed), with the 64-entry directory as the widest walk.
const BENCH: &[&str] = &[
    "fin", "", "find --", "ls -", "ls /et", "ls /etc/", "ls /big/en", "cat ./", "find . | select ",
    "find . | where x > 1 | sort mt", "datalog { fi", "datalog { parent(?a, ?b) :- a", "x | datalog { ch",
    "fs", "lsb", "find . --na", "ls /big/", "describe", "ls | select k", "datalog { file(?a) } | sel",
];

#[test]
fn m8_p99_within_50ms() {
    let _g = setup();
    let budget = Duration::from_millis(50);
    let mut lat: Vec<Duration> = (0..1000)
        .map(|i| {
            let t = Instant::now();
            let (st, _) = request(BENCH[i % BENCH.len()], REQ_NO_CACHE);
            let d = t.elapsed();
            assert_eq!(st, CP_OK, "{:?}", BENCH[i % BENCH.len()]);
            d
        })
        .collect();
    lat.sort();
    let (p50, p99, max) = (lat[499], lat[989], lat[999]);
    eprintln!("completion latency over 1000 cold queries: p50 {p50:?} p99 {p99:?} max {max:?} (budget {budget:?})");
    assert!(p99 <= budget, "p99 {p99:?} over {budget:?}");
}

// ---- Bounds: hostile line shapes and the 64-byte item slot.

#[test]
fn tab_on_a_full_buffer_leaves_the_line_unchanged() {
    let _g = setup();
    let line = format!("{}fin", " ".repeat(4092));
    assert_eq!(tab(&line), (LE_ERR_BUF_FULL, line.clone()), "'d ' does not fit in 4095+2 > 4096");
    let line = format!("{}fin", " ".repeat(4091));
    assert_eq!(tab(&line), (LE_OK, format!("{}find ", " ".repeat(4091))), "exactly fills the buffer");
}

#[test]
fn tab_with_the_cursor_inside_a_token_inserts_at_the_cursor() {
    let _g = setup();
    unsafe {
        _le_init();
        _le_reset();
        assert_eq!(_le_insert_bytes(b"finx".as_ptr(), 4), 0);
        assert_eq!(_le_dispatch_key(0x02), LE_OK, "C-b");
        assert_eq!(_le_dispatch_key(0x09), LE_OK);
        let mut out = vec![0u8; 64];
        let r = _le_get_buffer(out.as_mut_ptr(), 64);
        out.truncate((r >> 32) as usize);
        assert_eq!(String::from_utf8(out).unwrap(), "find x");
    }
}

#[test]
fn oversize_and_deep_inputs_are_refused_without_overrun() {
    let _g = setup();
    let long_word = format!("ls /{}", "a".repeat(3000));
    assert_eq!(tab(&long_word), (LE_NO_COMPLETION, long_word.clone()), "prefix+context past the 640-byte request");
    assert_eq!(complete(&long_word).status, 0x2F00);
    let deep = format!("ls {}x", "a/".repeat(130));
    assert_eq!(complete(&deep).items.len(), 0, "anchor past TG_MAX_ANCHOR_BYTES");
    let pipes = format!("find . {}| select nam", "| where x ".repeat(40));
    let a = complete(&pipes);
    assert!(a.status == CP_OK || a.status == CP_NO_CONTEXT, "{:#x}", a.status);
    let quoted = complete("cat \"a b\" ./RE");
    assert_eq!(quoted.texts(), ["README"], "a closed quoted token with a space");
}

#[test]
fn offer_fills_the_item_slot_exactly_and_drops_overlong_text() {
    let _g = setup();
    complete("");
    let n0 = unsafe { _cpl_n_cand } as usize;
    let name: Vec<u8> = (0..56).map(|i| b'a' + (i % 26) as u8).collect();
    unsafe {
        std::ptr::write_bytes((std::ptr::addr_of!(_cpl_cands) as *mut u8).add((n0 + 1) * 64), 0xEE, 64);
        _cpl_offer(1, 0, 0, 0, name.as_ptr(), 56);
        _cpl_offer(1, 0, 0, 0, name.as_ptr(), 57);
        assert_eq!(_cpl_n_cand as usize, n0 + 1, "57 bytes is dropped, 56 kept");
        assert!(_cpl_dropped >= 1);
        let it = &_cpl_cands[n0 * 64..n0 * 64 + 64];
        assert_eq!((it[0], it[1]), (1, 56));
        assert_eq!(&it[8..64], &name[..]);
        assert!(_cpl_cands[(n0 + 1) * 64..(n0 + 2) * 64].iter().all(|&b| b == 0xEE), "no spill past the slot");
        for i in 0..200 {
            let t = format!("zz{i}");
            _cpl_offer(1, 0, 0, 0, t.as_ptr(), t.len() as u64);
        }
        assert_eq!(_cpl_n_cand, 128, "CPL_CAND_MAX");
    }
}

#[test]
fn cache_key_separates_context_from_prefix() {
    let _g = setup();
    let k = |c: &[u8], p: &[u8]| unsafe { _cch_key(7, c.as_ptr(), c.len() as u64, p.as_ptr(), p.len() as u64) };
    assert_ne!(k(b"ab", b"c"), k(b"a", b"bc"));
    assert_ne!(k(b"", b"abc"), k(b"abc", b""));
    assert_ne!(
        unsafe { _cch_key(1, b"x".as_ptr(), 1, b"y".as_ptr(), 1) },
        unsafe { _cch_key(2, b"x".as_ptr(), 1, b"y".as_ptr(), 1) }
    );
}

#[test]
fn lru_is_not_fifo() {
    let _g = setup();
    let item = [0u8; 64];
    let key = |i: u64| unsafe { _cch_key(i, std::ptr::null(), 0, std::ptr::null(), 0) };
    let mut out = [0u8; 64];
    for i in 0..16 {
        unsafe { _cch_insert(key(i), 0, item.as_ptr(), 1, 0) };
    }
    for i in 0..15 {
        assert_eq!(unsafe { _cch_lookup(key(i), 0, out.as_mut_ptr(), 1) } & 1, 1);
    }
    unsafe { _cch_insert(key(99), 0, item.as_ptr(), 1, 0) };
    assert_eq!(unsafe { _cch_lookup(key(15), 0, out.as_mut_ptr(), 1) }, 0, "only 15 was never re-read");
    assert_eq!(unsafe { _cch_lookup(key(0), 0, out.as_mut_ptr(), 1) } & 1, 1, "FIFO would have evicted 0");
}
