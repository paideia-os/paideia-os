//! cap_row_gen (design/capabilities/per-task-cspace.md step 1): cap/mint.pdx's generation column against a
//! Rust model. A mint or a bump moves its row's generation by exactly one, nothing else moves any row, and a
//! slot past the table has no generation, so a (row, generation) handle never matches its row once reminted.
use proptest::prelude::*;

const SLOTS: u64 = 256; // CAP_SLOT_MAX

extern "sysv64" {
    fn cap_mint_write(slot: u64, kind: u64, rights: u64, target: u64);
    fn cap_row_gen_bump(slot: u64);
    fn cap_row_gen_get(slot: u64) -> u64;
}

// cap/mint.pdx's cap_mint allocates through the slab; this test mints by slot and never calls it.
#[no_mangle]
pub extern "sysv64" fn slab_alloc() -> u64 {
    SLOTS
}

#[derive(Debug, Clone)]
enum Op {
    Mint(u64), // cap_mint_write has no bound of its own: its callers keep slot below SLOTS
    Bump(u64),
    Get(u64),
}

fn op() -> impl Strategy<Value = Op> {
    prop_oneof![
        (0..SLOTS).prop_map(Op::Mint),
        (0..SLOTS + 64).prop_map(Op::Bump),
        (0..SLOTS + 64).prop_map(Op::Get),
    ]
}

proptest! {
    #[test]
    fn generations_follow_the_model(ops in prop::collection::vec(op(), 1..96)) {
        let mut model: Vec<u64> = (0..SLOTS).map(|s| unsafe { cap_row_gen_get(s) }).collect();
        let mut mints = vec![0u64; SLOTS as usize];
        let mut handles: Vec<(u64, u64, u64)> = Vec::new(); // (row, generation, mints of the row so far)
        for o in ops {
            match o {
                Op::Mint(s) => {
                    unsafe { cap_mint_write(s, 5, 1, 0xA1) };
                    model[s as usize] += 1;
                    mints[s as usize] += 1;
                }
                Op::Bump(s) => {
                    unsafe { cap_row_gen_bump(s) };
                    if s < SLOTS { model[s as usize] += 1; }
                }
                Op::Get(s) => {
                    let g = unsafe { cap_row_gen_get(s) };
                    prop_assert_eq!(g, if s < SLOTS { model[s as usize] } else { 0 });
                    if s < SLOTS { handles.push((s, g, mints[s as usize])); }
                }
            }
        }
        for s in 0..SLOTS {
            prop_assert_eq!(unsafe { cap_row_gen_get(s) }, model[s as usize]);
        }
        for (row, gen, seen) in handles {
            if mints[row as usize] > seen {
                prop_assert_ne!(unsafe { cap_row_gen_get(row) }, gen, "row {} reminted under a live handle", row);
            }
        }
    }
}
