---
issue: 2579
subsystem: mm
touching:
  - src/kernel/core/mm/frame_alloc.pdx                  (the frame pool)
  - src/kernel/core/mm/frame_seed.pdx                   (boot seed from the firmware memory map)
  - src/kernel/core/mm/frame_seed_efi.pdx               (its UEFI half)
  - src/kernel/core/mm/mem_grant.pdx                    (grant rows, fault path, release, teardown hook)
  - src/kernel/core/syscall/handlers/sys_mem_grant.pdx  (sysno 150)
  - src/kernel/core/syscall/handlers/sys_exit.pdx       (step 2.85: mem_grant_exit)
  - tests/kernel/mm/frame_alloc_pool.pdx, tests/kernel/mm/mem_grant_rows.pdx (L1)
---

# Frame pool and demand-zero memory grants

Step 1 of `design/pdxfs/kek-derivation-home.md` ("What remains"): a ring-3 image can hold the Argon2id
arena (`LPV_ARGON2_M_COST_KIB`) without mapping it eagerly, so `tools/gates/verify-user-images.py` keeps
bounding what an image maps at load.

## 1. Frame pool

- **Source.** The firmware memory map, read once by `frame_alloc_seed_boot`: the PVH `hvm_start_info`
  memmap (RAM entries) under QEMU `-kernel`, whose pointer the boot stub keeps in `_pvh_start_info_pa`,
  or `EfiConventionalMemory` under UEFI less what `boot_env_t` hands over (`frame_seed_efi`, through
  `boot_free_next` in `reserve.pdx`). Only RAM above the kernel image (`_bss_end`) and below
  `FRAME_ALLOC_PA_LIMIT` is taken.
- **PA/VA contract.** `frame_alloc` returns a genuine PA. A PTE takes it as is. The kernel touches the
  frame at `pa + KERNEL_VMA_BASE`, the PML4[256] alias of low memory, which is why the limit exists.
  This is the opposite of `phys_alloc`'s VA-form contract, and the two never mix: a frame belongs to the
  pool it came from.
- **State.** One bit per frame below the limit, set meaning free, so the zero state is an empty pool.
  `frame_free` refuses a frame outside every seeded extent (MMIO, kernel image), a frame that is already
  free, and an unaligned address.
- **Reservation.** `frame_reserve(n)` promises n free frames. `frame_alloc` never takes a promised frame;
  `frame_alloc_reserved` takes one only against a promise. A grant that succeeds cannot fail at fault time.
- **Reclaim.** `frame_free` returns the frame at once. Allocation is lowest address first.
- **Locking.** One `xchg` spinlock. Every caller runs with IF=0 (syscall `FMASK`, the #PF interrupt
  gate), so the lock never spins against its own CPU.
- `_phys_page_pool` stays the allocator for page tables, boot structures, image frames and CoW, whose
  frames are refcounted in `frame_meta`. Pool frames have no refcount, because they are never shared.

## 2. Grants

| Operation | Effect |
|---|---|
| `mem_grant(1, len, 0)` | reserves `len` rounded up to pages, returns the base of a free slot |
| first touch of a page | the #PF handler maps one reserved frame there, zeroed, with `MEM_GRANT_PTE_FLAGS` |
| `mem_grant(2, base)` | unmaps and frees the touched frames, drops the untouched reservation, returns the touched count |
| `sys_exit_body` (exit, or a kill through `fault_kill` or `oom_kill_current`) | the same for every grant of the dying task (`mem_grant_exit`), while its address space is still intact |
| `aspace_teardown` | the same for every grant of an address space torn down without an exit: execve, a failed fork |

- **Window.** `MEM_GRANT_SLOTS` slots of `1 << MEM_GRANT_SPAN_SHIFT` bytes from `MEM_GRANT_BASE`, all in
  the user half. A fault finds its slot by arithmetic.
- **Fault checks.** A ring-3 data access to a not-present page, inside a live slot's length, by the task
  that owns the row. The leaf is user, writable and NX (W^X). Any other fault falls through to the
  existing kill path. `mem_grant_take` is the unprivileged half (frame and accounting), so L1 covers it.
- **Exit.** A zombie may never be reaped, so frames and reservation go back at exit, not at teardown.
- **Row.** One per pid in `_mem_grant_rows`, keyed by `_pid_gen[pid]` and the task's `user_pml4_va`. A
  recycled pid or an execve'd image reads as having no grants.
- **Accounting.** A task's live grants total at most `MEM_GRANT_TASK_PAGES`: the arena plus headroom,
  below what the pool holds on the smallest supported guest. The reservation bounds all tasks together.
- **`PTE_GRANT`** (a software-available PTE bit) marks a grant leaf. `aspace_clone_cow` skips it, so a
  grant is not inherited across fork and no key material reaches a child. `aspace_teardown` returns its
  frame to this pool rather than to `phys_free`.
- **Not a `cap_table` slot.** The grant is a capability held in the task's row. A VA range means
  something only in its own address space, while `cap_table` KIND_MEMORY slots move between tasks over
  pipe edges (`pet_mem_cap_ok`).

## 3. Precedent

- seL4 untyped memory (Klein et al., SOSP 2009): memory authority is explicit and bounded; the reservation plays retype.
- Barrelfish self-paging with RAM capabilities (Baumann et al., SOSP 2009): a process asks for memory and owns its mapping.
- Linux demand-zero anonymous memory under `vm.overcommit_memory=2`: commit is charged at mmap, frames arrive on first touch.
- Linux `MADV_DONTFORK` / `MADV_WIPEONFORK`: key and PRNG arenas are kept out of children.

## 4. Limits

- Kernel copy-in/out (`user_read_bytes_via_walk`) does not fault a grant page in. A page must be touched
  before it is passed to a syscall, or the call fails with `-EFAULT`.
- Frames are zeroed when mapped, not when freed. `keyd` wipes its arena before it releases it.
- PVH boot modules are not carved out, since none are loaded. Frames above the limit are unused, and so
  is RAM past `FRAME_ALLOC_MAX_EXTENTS` extents; the seed logs how many frames that dropped.
- Release relies on the CR3 reload on the way back to ring 3 to drop stale TLB entries. PCID would need
  an explicit flush here.
