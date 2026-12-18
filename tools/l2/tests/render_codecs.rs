//! R129.M6-M8: libpdx-pds-parser raster codecs (render_buf, png_enc, sixel, kitty_tx, chart, kitty_probe)
//! against independent decoders: base64, crc32fast and miniz_oxide, plus Rust Sixel and APC readers.
//! The encoders keep scratch state in `.bss`, so every test holds LOCK.
use base64::Engine;
use proptest::prelude::*;
use std::sync::{Mutex, MutexGuard};

extern "sysv64" {
    fn _rb_init(rb: *mut u64, base: *mut u8, cap: u64);
    fn _rb_b64(rb: *mut u64, src: *const u8, len: u64);
    fn _rb_dec(rb: *mut u64, n: u64);
    fn _rb_result(rb: *const u64) -> u64;
    fn _png_crc32(src: *const u8, len: u64) -> u64;
    fn _png_adler32(adler: u64, src: *const u8, len: u64) -> u64;
    fn _png_encode(rb: *mut u64, px: *const u8, dims: u64);
    fn _sx_encode(rb: *mut u64, px: *const u8, dims: u64);
    fn _kx_transmit(rb: *mut u64, dims: u64, ctl: u64, src: *const u8, len: u64);
    fn _kp_emit(rb: *mut u64);
    fn _kp_check(buf: *const u8, len: u64) -> u64;
    fn _ch_sparkline(rb: *mut u64, values: *const u64, n: u64);
    fn _ch_raster(px: *mut u8, dims: u64, values: *const u64, n: u64, kind: u64);
}

static LOCK: Mutex<()> = Mutex::new(());
fn lock() -> MutexGuard<'static, ()> {
    LOCK.lock().unwrap_or_else(|e| e.into_inner())
}

const ST_MASK: u64 = 0xFFFF_FFFF;
const OUT_TOO_SMALL: u64 = 0x5D01;
const PROBE_MISMATCH: u64 = 0x5D0B;

fn dims(w: usize, h: usize) -> u64 {
    ((w as u64) << 32) | h as u64
}

/// Runs `f` against a fresh writer of `cap` bytes; returns (bytes kept, status, count).
fn write_with(cap: usize, f: impl FnOnce(*mut u64)) -> (Vec<u8>, u64, usize) {
    let mut buf = vec![0u8; cap];
    let mut rb = [0u64; 4];
    unsafe {
        _rb_init(rb.as_mut_ptr(), buf.as_mut_ptr(), cap as u64);
        f(rb.as_mut_ptr());
        let r = _rb_result(rb.as_ptr());
        let n = (r >> 32) as usize;
        buf.truncate(n.min(cap));
        (buf, r & ST_MASK, n)
    }
}

fn write(f: impl FnOnce(*mut u64)) -> Vec<u8> {
    let (b, st, _) = write_with(1 << 21, f);
    assert_eq!(st, 0);
    b
}

// ---- PNG ----------------------------------------------------------------------------------------

/// Checks the chunk layout and CRCs, inflates IDAT with miniz_oxide and returns (w, h, rows).
fn png_decode(b: &[u8]) -> (usize, usize, Vec<u8>) {
    assert_eq!(&b[..8], b"\x89PNG\r\n\x1a\n");
    let mut i = 8;
    let mut chunks = Vec::new();
    while i < b.len() {
        let n = u32::from_be_bytes(b[i..i + 4].try_into().unwrap()) as usize;
        let body = &b[i + 4..i + 8 + n];
        let crc = u32::from_be_bytes(b[i + 8 + n..i + 12 + n].try_into().unwrap());
        assert_eq!(crc32fast::hash(body), crc, "chunk CRC");
        chunks.push((&body[..4], &body[4..]));
        i += 12 + n;
    }
    assert_eq!(i, b.len());
    let names: Vec<&[u8]> = chunks.iter().map(|c| c.0).collect();
    assert_eq!(names, [&b"IHDR"[..], b"IDAT", b"IEND"]);
    let ihdr = chunks[0].1;
    let w = u32::from_be_bytes(ihdr[0..4].try_into().unwrap()) as usize;
    let h = u32::from_be_bytes(ihdr[4..8].try_into().unwrap()) as usize;
    assert_eq!(&ihdr[8..], &[8, 6, 0, 0, 0]);
    let raw = miniz_oxide::inflate::decompress_to_vec_zlib(chunks[1].1).expect("zlib stream");
    assert_eq!(raw.len(), h * (1 + 4 * w));
    let mut px = Vec::with_capacity(w * h * 4);
    for row in raw.chunks(1 + 4 * w) {
        assert_eq!(row[0], 0, "filter type");
        px.extend_from_slice(&row[1..]);
    }
    (w, h, px)
}

fn png_encode(px: &[u8], w: usize, h: usize) -> Vec<u8> {
    let _g = lock();
    write(|rb| unsafe { _png_encode(rb, px.as_ptr(), dims(w, h)) })
}

#[test]
fn png_multi_block_roundtrip() {
    // 200x100 RGBA is 80100 raw bytes: two stored blocks.
    let (w, h) = (200, 100);
    let px: Vec<u8> = (0..w * h * 4).map(|i| (i * 7 + i / 13) as u8).collect();
    let b = png_encode(&px, w, h);
    let raw = h * (1 + 4 * w);
    assert_eq!(b.len(), 8 + 25 + 12 + 2 + raw + 5 * raw.div_ceil(65535) + 4 + 12);
    assert_eq!(png_decode(&b), (w, h, px));
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(64))]

    #[test]
    fn png_roundtrip(w in 1usize..48, h in 1usize..48, seed in any::<u64>()) {
        let px: Vec<u8> = (0..w * h * 4).map(|i| (seed.rotate_left(i as u32 % 64) ^ i as u64) as u8).collect();
        let b = png_encode(&px, w, h);
        prop_assert_eq!(png_decode(&b), (w, h, px));
    }
}

proptest! {
    #[test]
    fn crc_and_adler_match(data in proptest::collection::vec(any::<u8>(), 0..2048)) {
        let _g = lock();
        let crc = unsafe { _png_crc32(data.as_ptr(), data.len() as u64) };
        prop_assert_eq!(crc, crc32fast::hash(&data) as u64);
        let (mut a, mut b) = (1u64, 0u64);
        for &x in &data { a = (a + x as u64) % 65521; b = (b + a) % 65521; }
        let adler = unsafe { _png_adler32(1, data.as_ptr(), data.len() as u64) };
        prop_assert_eq!(adler, (b << 16) | a);
    }

    #[test]
    fn b64_and_dec_match(data in proptest::collection::vec(any::<u8>(), 0..300), n in any::<u64>()) {
        let _g = lock();
        let out = write(|rb| unsafe { _rb_b64(rb, data.as_ptr(), data.len() as u64); _rb_dec(rb, n) });
        let want = format!("{}{}", base64::engine::general_purpose::STANDARD.encode(&data), n);
        prop_assert_eq!(String::from_utf8(out).unwrap(), want);
    }

    #[test]
    fn overflow_keeps_prefix_and_counts(data in proptest::collection::vec(any::<u8>(), 1..200), cap in 0usize..64) {
        let _g = lock();
        let want = base64::engine::general_purpose::STANDARD.encode(&data);
        let (kept, st, n) = write_with(cap, |rb| unsafe { _rb_b64(rb, data.as_ptr(), data.len() as u64) });
        prop_assert_eq!(n, want.len());
        prop_assert_eq!(st, if want.len() > cap { OUT_TOO_SMALL } else { 0 });
        prop_assert_eq!(&kept[..], &want.as_bytes()[..want.len().min(cap)]);
    }
}

// ---- Sixel --------------------------------------------------------------------------------------

fn quant(p: &[u8]) -> Option<usize> {
    if p[3] < 128 {
        return None;
    }
    let l = |v: u8| (v as usize * 6) >> 8;
    Some(l(p[0]) * 36 + l(p[1]) * 6 + l(p[2]))
}

fn num(s: &[u8], i: &mut usize) -> usize {
    let st = *i;
    while *i < s.len() && s[*i].is_ascii_digit() {
        *i += 1;
    }
    assert!(*i > st, "number expected at {st}");
    std::str::from_utf8(&s[st..*i]).unwrap().parse().unwrap()
}

/// A Sixel reader for the subset the encoder emits; every pixel must be painted at most once.
fn sixel_decode(s: &[u8]) -> (usize, usize, Vec<Option<usize>>) {
    assert!(s.starts_with(b"\x1bP0;1;0q\"1;1;") && s.ends_with(b"\x1b\\"));
    let body = &s[13..s.len() - 2];
    let mut i = 0;
    let w = num(body, &mut i);
    assert_eq!(body[i], b';');
    i += 1;
    let h = num(body, &mut i);
    let mut img = vec![None; w * h];
    let (mut color, mut x, mut y0) = (usize::MAX, 0, 0);
    while i < body.len() {
        match body[i] {
            b'#' => {
                i += 1;
                let c = num(body, &mut i);
                if body.get(i) == Some(&b';') {
                    let mut rgb = [0; 4];
                    for v in rgb.iter_mut() {
                        i += 1;
                        *v = num(body, &mut i);
                    }
                    assert_eq!(rgb, [2, c / 36 * 20, c / 6 % 6 * 20, c % 6 * 20], "palette entry {c}");
                } else {
                    color = c;
                }
            }
            b'$' => { x = 0; i += 1; }
            b'-' => { x = 0; y0 += 6; i += 1; }
            _ => {
                let mut n = 1;
                if body[i] == b'!' {
                    i += 1;
                    n = num(body, &mut i);
                    assert!(n >= 4, "short run");
                }
                let bits = body[i] - 0x3F;
                assert!(bits < 64);
                for _ in 0..n {
                    for r in 0..6 {
                        if bits >> r & 1 == 1 {
                            assert!(y0 + r < h && x < w);
                            assert!(img[(y0 + r) * w + x].replace(color).is_none(), "overpaint");
                        }
                    }
                    x += 1;
                }
                i += 1;
            }
        }
    }
    (w, h, img)
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(96))]

    #[test]
    fn sixel_roundtrip(w in 1usize..80, h in 1usize..20, px in proptest::collection::vec(any::<u8>(), 80 * 20 * 4),
                       few in any::<bool>()) {
        // `few` posterises the image so runs and shared colours occur.
        let px: Vec<u8> = px[..w * h * 4].iter().map(|&v| if few { v & 0xC0 } else { v }).collect();
        let _g = lock();
        let s = write(|rb| unsafe { _sx_encode(rb, px.as_ptr(), dims(w, h)) });
        let want: Vec<Option<usize>> = px.chunks(4).map(quant).collect();
        prop_assert_eq!(sixel_decode(&s), (w, h, want));
    }
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(32))]

    // Runs past 255 and the full width cap, over heights that leave a partial last band.
    #[test]
    fn sixel_wide_roundtrip(w in prop_oneof![Just(1024usize), Just(1023), Just(256), Just(257), 200usize..1025], h in 1usize..14,
                            px in proptest::collection::vec(any::<u8>(), 1024 * 14 * 4), mode in 0u8..3) {
        let px: Vec<u8> = px[..w * h * 4].iter().enumerate().map(|(i, &v)| match mode {
            0 => if i % 4 == 3 { 0xFF } else { 0x80 },
            1 => v & 0xC0,
            _ => v,
        }).collect();
        let _g = lock();
        let s = write(|rb| unsafe { _sx_encode(rb, px.as_ptr(), dims(w, h)) });
        let want: Vec<Option<usize>> = px.chunks(4).map(quant).collect();
        prop_assert_eq!(sixel_decode(&s), (w, h, want));
    }
}

#[test]
fn sixel_rejects_bad_dims() {
    let _g = lock();
    let px = vec![0xFFu8; 4 * 1025];
    for d in [dims(0, 1), dims(1025, 1), dims(1, 0)] {
        let (b, st, n) = write_with(1 << 16, |rb| unsafe { _sx_encode(rb, px.as_ptr(), d) });
        assert_eq!((b.len(), st, n), (0, 0, 0), "dims {d:#x}");
    }
}

// ---- Kitty --------------------------------------------------------------------------------------

/// Splits a stream into (control, payload) per APC; panics on anything outside an envelope.
fn apcs(s: &[u8]) -> Vec<(String, Vec<u8>)> {
    let mut out = Vec::new();
    let mut i = 0;
    while i < s.len() {
        assert!(s[i..].starts_with(b"\x1b_G"));
        let end = i + s[i..].windows(2).position(|p| p == b"\x1b\\").unwrap();
        let body = &s[i + 3..end];
        let (ctl, pay) = match body.iter().position(|&c| c == b';') {
            Some(k) => (&body[..k], &body[k + 1..]),
            None => (body, &b""[..]),
        };
        out.push((String::from_utf8(ctl.to_vec()).unwrap(), pay.to_vec()));
        i = end + 2;
    }
    out
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(64))]

    #[test]
    fn kitty_chunks_reassemble(data in proptest::collection::vec(any::<u8>(), 0..10000), id in 0u64..5, rgba in any::<bool>()) {
        let fmt = if rgba { 32 } else { 24 };
        let _g = lock();
        let s = write(|rb| unsafe { _kx_transmit(rb, dims(7, 3), (id << 32) | fmt, data.as_ptr(), data.len() as u64) });
        let env = apcs(&s);
        prop_assert_eq!(env.len(), data.len().div_ceil(3072).max(1));
        let mut head = format!("a=T,f={fmt},s=7,v=3");
        if id != 0 { head += &format!(",q=2,i={id}"); }
        let mut joined = Vec::new();
        for (k, (ctl, pay)) in env.iter().enumerate() {
            let m = if k + 1 < env.len() { 1 } else { 0 };
            let want = if k == 0 { format!("{head},m={m}") } else { format!("m={m}") };
            prop_assert_eq!(ctl, &want);
            prop_assert!(pay.len() <= 4096 && pay.len() % 4 == 0);
            joined.extend(base64::engine::general_purpose::STANDARD.decode(pay).unwrap());
        }
        prop_assert_eq!(&joined, &data);
        let c = unsafe { _kp_check(s.as_ptr(), s.len() as u64) };
        let bit = if env.len() > 1 { 0x04 } else if rgba { 0x02 } else { 0 };
        prop_assert_eq!(c, bit << 32);
    }
}

#[test]
fn kitty_chunk_boundaries() {
    // Exact multiples of the raw chunk size must close with m=0 and never emit an empty trailing chunk.
    let _g = lock();
    for len in [0usize, 1, 2, 3, 3071, 3072, 3073, 6143, 6144, 6145, 9216, 9217] {
        let data: Vec<u8> = (0..len).map(|i| (i * 13 + 7) as u8).collect();
        let s = write(|rb| unsafe { _kx_transmit(rb, dims(1, 1), (9 << 32) | 24, data.as_ptr(), len as u64) });
        let env = apcs(&s);
        assert_eq!(env.len(), len.div_ceil(3072).max(1), "len {len}");
        assert!(env.last().unwrap().0.ends_with("m=0") && env[..env.len() - 1].iter().all(|e| e.0.ends_with("m=1")));
        assert!(env[..env.len() - 1].iter().all(|e| e.1.len() == 4096), "len {len}");
        let joined: Vec<u8> = env.iter().flat_map(|e| base64::engine::general_purpose::STANDARD.decode(&e.1).unwrap()).collect();
        assert_eq!(joined, data, "len {len}");
    }
}

fn probe_stream() -> Vec<u8> {
    let _g = lock();
    write(|rb| unsafe { _kp_emit(rb) })
}

#[test]
fn probe_png_is_the_2x2_image() {
    let s = probe_stream();
    let env = apcs(&s);
    let ctls: Vec<&str> = env.iter().map(|e| e.0.as_str()).collect();
    assert_eq!(ctls, ["a=q,q=2,i=1,s=1,v=1,f=24", "a=T,f=32,s=2,v=2,q=2,i=2,m=0", "a=T,f=32,s=32,v=32,q=2,i=3,m=1",
                      "m=0", "a=T,f=100,s=2,v=2,q=2,i=4,m=0", "a=p,q=2,i=2", "a=d,d=I,q=2,i=2"]);
    let b64 = base64::engine::general_purpose::STANDARD;
    let rgba = b64.decode(&env[1].1).unwrap();
    let png = b64.decode(&env[4].1).unwrap();
    assert_eq!(png_decode(&png), (2, 2, rgba));
}

#[test]
fn probe_prefixes_pass_only_at_closed_boundaries() {
    let s = probe_stream();
    assert_eq!(unsafe { _kp_check(s.as_ptr(), s.len() as u64) }, 0x3F << 32);
    // Envelope ends, except the one inside the chunked transmit (third APC).
    let mut ends = vec![0];
    let mut i = 0;
    while let Some(p) = s[i..].windows(2).position(|p| p == b"\x1b\\") {
        i += p + 2;
        ends.push(i);
    }
    ends.remove(3);
    for len in 0..s.len() {
        let st = unsafe { _kp_check(s.as_ptr(), len as u64) } & ST_MASK;
        assert_eq!(st == 0, ends.contains(&len), "prefix {len}");
    }
}

proptest! {
    #[test]
    fn probe_rejects_foreign_bytes(pos in 0usize..5788, byte in prop_oneof![Just(b'!'), Just(b'\n'), Just(0u8), Just(0x80u8), Just(b'|')]) {
        let mut s = probe_stream();
        let pos = pos % s.len();
        s[pos] = byte;
        let st = unsafe { _kp_check(s.as_ptr(), s.len() as u64) } & ST_MASK;
        prop_assert_eq!(st, PROBE_MISMATCH);
    }
}

// ---- Charts -------------------------------------------------------------------------------------

fn spark_ref(v: &[u64]) -> String {
    let (lo, hi) = (*v.iter().min().unwrap(), *v.iter().max().unwrap());
    v.iter()
        .map(|&x| {
            let level = if hi == lo { 3 } else { ((x - lo) as u128 * 7 / (hi - lo) as u128) as u32 };
            char::from_u32(0x2581 + level).unwrap()
        })
        .collect()
}

fn raster_ref(w: usize, h: usize, v: &[u64], bar: bool) -> Vec<u32> {
    let mut px = vec![0u32; w * h];
    px[(h - 1) * w..].fill(0xFF80_8080);
    let (lo, hi) = (*v.iter().min().unwrap(), *v.iter().max().unwrap());
    let top = h - 2;
    let n = v.len();
    let mut prev = 0;
    for x in 0..w {
        let i = x * n / w;
        let y = if hi == lo { top / 2 } else { top - ((v[i] - lo) as u128 * top as u128 / (hi - lo) as u128) as usize };
        let (y0, y1) = if bar {
            if w >= 3 * n && (x + 1) * n / w != i {
                continue;
            }
            (y, top)
        } else {
            let p = if x == 0 { y } else { prev };
            prev = y;
            (p.min(y), p.max(y))
        };
        for yy in y0..=y1 {
            px[yy * w + x] = 0xFF50_AF4C;
        }
    }
    px
}

proptest! {
    #[test]
    fn sparkline_matches(v in proptest::collection::vec(prop_oneof![0u64..1u64 << 62, any::<u64>()], 1..64)) {
        let _g = lock();
        let out = write(|rb| unsafe { _ch_sparkline(rb, v.as_ptr(), v.len() as u64) });
        prop_assert_eq!(String::from_utf8(out).unwrap(), spark_ref(&v));
    }

    #[test]
    fn raster_matches(w in 1usize..160, h in 3usize..48, bar in any::<bool>(),
                      v in proptest::collection::vec(prop_oneof![0u64..1000, any::<u64>()], 1..40), flat in any::<bool>()) {
        let v: Vec<u64> = if flat { vec![v[0]; v.len()] } else { v };
        let mut px = vec![0u8; w * h * 4];
        {
            let _g = lock();
            unsafe { _ch_raster(px.as_mut_ptr(), dims(w, h), v.as_ptr(), v.len() as u64, if bar { 2 } else { 1 }) };
        }
        let got: Vec<u32> = px.chunks(4).map(|p| u32::from_le_bytes(p.try_into().unwrap())).collect();
        prop_assert_eq!(got, raster_ref(w, h, &v, bar));
    }
}

// ---- PNG block and buffer boundaries ------------------------------------------------------------

fn png_len(w: usize, h: usize) -> usize {
    let raw = h * (1 + 4 * w);
    8 + 25 + 12 + 2 + raw + 5 * raw.div_ceil(65535) + 4 + 12
}

fn png_px(w: usize, h: usize) -> Vec<u8> {
    (0..w * h * 4).map(|i| (i * 31 + i / 251) as u8).collect()
}

#[test]
fn png_block_and_buffer_boundaries() {
    let _g = lock();
    // raw = h * (1 + 4w): exactly one block, exactly two, one over, and degenerate shapes.
    for (w, h) in [(1, 13107), (4, 3855), (1, 26214), (1, 26215), (1, 1), (1, 300), (300, 1), (16384, 1),
                   (16383, 1), (16385, 1), (255, 257), (257, 255), (1000, 3), (3, 1000)] {
        let px = png_px(w, h);
        let n = png_len(w, h);
        let (b, st, count) = write_with(n, |rb| unsafe { _png_encode(rb, px.as_ptr(), dims(w, h)) });
        assert_eq!((st, count, b.len()), (0, n, n), "{w}x{h} at exact cap");
        assert_eq!(png_decode(&b), (w, h, px.clone()), "{w}x{h}");
        let (_, st, count) = write_with(n - 1, |rb| unsafe { _png_encode(rb, px.as_ptr(), dims(w, h)) });
        assert_eq!((st, count), (OUT_TOO_SMALL, n), "{w}x{h} one short");
        let (_, st, count) = write_with(0, |rb| unsafe { _png_encode(rb, px.as_ptr(), dims(w, h)) });
        assert_eq!((st, count), (OUT_TOO_SMALL, n), "{w}x{h} cap 0");
    }
}
