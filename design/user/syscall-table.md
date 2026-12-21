# SC+ Syscall Table (Frozen — R15.M4; extended through R86/R72/R73)

## Purpose

Canonical syscall table for the paideia-os user↔kernel ABI (SC+ family).
This document is the source of truth for the kernel dispatch table
(`src/kernel/core/syscall/dispatch.pdx`): kernel implementation
materializes exactly these numbers, argument slots, and return
conventions.

Numbers reserved but unlisted are `ENOSYS` until a follow-up round
extends this table. R90-XREPO.009 (paideia-os #2003) refreshed this
document to match live dispatch through sysno 95; R90-XREPO.010.M1-008
(paideia-os #2116) extended the refresh through sysno 107 plus the
out-of-band sysnos 517 (`cwd_resolve`) and 527 (`pdxfs_fault_inject`).

## Calling Convention

paideia-os user programs enter the kernel via the `SYSCALL` instruction.
Register roles:

| Register | Role |
|----------|------|
| `rax` | Syscall number (input) / return value (output) |
| `rdi` | arg 0 |
| `rsi` | arg 1 |
| `rdx` | arg 2 |
| `r10` | arg 3 (per Linux SYSCALL — `rcx` is clobbered by the CPU) |
| `r8`  | arg 4 |
| `r9`  | arg 5 |

Return: `rax` holds a non-negative result on success, or a negative
errno on failure. No arguments are passed on the stack. `rcx` and `r11`
are clobbered by `SYSCALL` semantics. All other GP registers are
preserved by the kernel.

## Syscall Table

| # | Name | Args (rdi, rsi, rdx, r10, r8, r9) | Return semantics |
|---|------|------------------------------------|------------------|
| 0 | `read` | `fd`, `buf`, `count` | bytes read (0 = EOF) or `-errno`. A pipe's read end blocks while the pipe is empty and a write end is open, and returns 0 once it is drained with none left; there is no non-blocking mode (`design/kernel/pipe.md`). |
| 1 | `write` | `fd`, `buf`, `count` | bytes written or `-errno`. A pipe's write end never blocks: it takes what fits (0 when full), or returns `-EPIPE` with no read end left. |
| 2 | `open` | `path`, `flags`, `mode` | fd (>= 0) or `-errno` |
| 3 | `close` | `fd` | 0 or `-errno` |
| 4 | `cap_invoke` | `slot`, `op_arg` | op-defined; retained from R13. A KIND_PDXFS_TXN slot another task holds: `INVOKE_DENIED` |
| 12 | `debug_puts` | `buf`, `count` | bytes emitted; kernel-owned debug channel (bypasses normal fd routing) |
| 13 | `dmesg` | `buf`, `len` | bytes copied out of the klog ring (newest-N tail per fix #2351) or `-errno` |
| 22 | `pipe` | `fds_out` | 0 or `-errno` (`-EFAULT`, `-ENFILE`, `-EMFILE`); writes `{read_fd, write_fd}` as two u64 at `fds_out`. Semantics: `design/kernel/pipe.md`. |
| 32 | `dup2` | `oldfd`, `newfd` | `newfd` or `-errno` |
| 39 | `getpid` | — | current pid (always succeeds) |
| 40 | `ipc_recv` | `endpoint_cap`, `hdr_out`, `payload_out`, `payload_cap` | `hdr.payload_len`, the bytes the sender published (the copy stops at `payload_cap` [31:0]), or `-errno` (`-EFAULT`, `-EBADF`, `-EACCES`, `-ECONNRESET`: its server died or its root was revoked, `-EBUSY`: another task is receiving on it). Blocks while the endpoint is empty. `payload_cap` bit 32 (`IPC_RECV_V2`) asks for the 32-byte header: the sender's transfers installed as the caller's slots, and the badge (§4.6). Contract: `design/ipc/userspace-server-substrate.md` §4.3. |
| 41 | `ipc_reply` | `endpoint_cap`, `hdr`, `payload`, `len` | as `ipc_send`, plus `-EINVAL` unless `hdr.op` has bit 7 set. A ver 2 header goes out on `endpoint_cap`, the reply handle, which the reply closes on every outcome but 1 (busy, kept for a retry) (§4.6). A ver 1 header's non-zero `reply_endpoint_id` is `-EINVAL`: a task names no global endpoint id (only kernel callers of the body route by it, and never to a fresh endpoint). |
| 42 | `ipc_send` | `endpoint_cap`, `hdr`, `payload`, `len` | 0; 1 (endpoint busy), 2 (no such endpoint) or 3 (`len` > 4088); or `-errno`: `-EBADMSG` when `hdr.payload_len` ≠ `len`, `-EFAULT`, `-EBADF`, `-EACCES`, `-ECONNRESET`. §4.3. A ver 2 header carries two transfers (`IPC_XFER_COPY`, `_MOVE`, `_REPLY`), refused with `-EINVAL`, `-EBADF`, `-EPERM` or `-ENOMEM` before anything is published (§4.6). |
| 43 | `svc_lookup` | `name_ptr`, `name_len` | endpoint id or `-errno` |
| 56 | `fork` | — (SC+ names it `clone`) | child pid to parent, `0` to child, `-errno` on failure |
| 59 | `execve` | `path`, `argv`, `envp` | does not return on success; `-errno` on failure. The image's sidecar must fit its tier (`design/capabilities/per-task-cspace.md` §Authenticating sidecars): T1 for a sealed tmpfs inode, else T2; `-EPERM` when it asks for more, `-EBUSY` when it asks for a singleton `ksvc` service a live task holds. |
| 60 | `exit` | `status` | never returns |
| 61 | `wait4` | `pid`, `wstatus`, `options`, `rusage` | reaped pid or `-errno` |
| 66 | `clock_read_ns` | — | u64 nanoseconds since boot (monotonic-non-decreasing); nullary — no arguments, no user pointer, no errno path. Body tail-calls `hpet_now_ns` (MAIN_COUNTER read at `_hpet_mmio_va+0xF0` multiplied by precomputed `period_ns`), falling back to 0 if the HPET MMIO map is absent (defence-in-depth for early-witness paths; every ring-3 boot path has HPET mapped before `boot_continue_after_ring3`). Callers today: the AML executor wall-clock probe (#1087 performance budget) and the R30 monotonicity witness. #1582 part A. |
| 70 | `pdxfs_txn_open` | `vol_slot` (KIND_VOLUME with `R_VOL_WRITE` on the root volume: the caller's own, such as its `KSVC_ROOT_VOLUME` copy), `mode` (`PXT_MODE_*`) | txn slot, held by the caller, or `-errno` (`SYS_PDXFS_TXN_OPEN_*`). The kernel assigns the txn id (`sys_pdxfs_txn_open.pdx` says why); why a volume cap: `design/kernel/pdxfs-syscalls.md` §4. |
| 71 | `pdxfs_open` | `vol_slot`, `path_ptr`, `flags` | pdxfs handle or `-errno` |
| 72 | `pdxfs_dir_readnext` | `dir_handle`, `entry_out_ptr` | 1 = entry filled, 0 = EOD, `-errno` on failure |
| 74 | `blkdev_cap_request` | `bus`, `devfn`, `flags` | KIND_BLOCK_DEVICE slot or `-errno` |
| 75 | `mount` | `src_slot`, `mp_path_ptr`, `fs_name_ptr`, `flags`, `data_ptr` | 0 or `-errno` |
| 76 | `umount` | `mp_path_ptr`, `flags`, `data_ptr` | 0 or `-errno` |
| 77 | `stat` | `path_ptr`, `path_len_hint`, `stat_buf_out` | 0 or `-errno`; fills 64-byte stat scratch at `stat_buf_out` |
| 78 | `getdents` | `fd`, `buf`, `cap` | bytes returned (0 = EOD) or `-errno`; record layout in `sys_getdents.pdx` §Record layout |
| 79 | `mkdir` | `path_ptr`, `path_len_hint`, `mode` | 0 or `-errno` |
| 80 | `rmdir` | `path_ptr`, `path_len_hint` | 0 or `-errno` |
| 81 | `unlink` | `path_ptr`, `path_len_hint` | 0 or `-errno` |
| 82 | `rename` | `old_ptr`, `old_len`, `new_ptr`, `new_len` | 0 or `-errno` |
| 83 | `taskinfo` | `idx`, `user_buf_va` | 0 or `-ENOENT` / `-ESRCH` / `-EFAULT`; fills a fixed **64-byte** record at `user_buf_va` for task-pool slot `idx` (record layout in `src/kernel/core/sched/task_info.pdx` §Record layout — pid/ppid/state/reserved u32s + `comm[16]` + three u64 fields appended by R60.M7-002). Record widened from 32→64 bytes by R60.M7-002 (paideia-os #1817); original landing was R57.M4-003 (#1799). Dispatch bounces via a kernel scratch (`_dispatch_taskinfo_scratch`) then `user_write_bytes_via_walk` on rc==0 only — an errno passthrough writes nothing to the user buffer. |
| 84 | `mountinfo` | `buf`, `cap` | bytes filled or `-errno`; mount-table snapshot for /bin/mount no-args |
| 85 | `chdir` | `path_ptr`, `path_len_hint` | 0 or `-errno`; hint is a walker CAP (255 typical), not exact strlen |
| 86 | `getcwd` | `buf`, `cap` | strlen (excl. NUL) or `-errno`; NUL-terminated on success |
| 87 | `socket` | `domain`, `type`, `proto` | fd (>= 0) or `-errno` |
| 88 | `bind` | `fd`, `sockaddr_ptr` | 0 or `-errno` |
| 89 | `listen` | `fd`, `backlog` | 0 or `-errno` |
| 90 | `accept` | `fd` | new-fd (>= 0) or `-errno` |
| 91 | `connect` | `fd`, `sockaddr_ptr`, `addrlen` | 0 or `-errno` |
| 92 | `send` | `fd`, `buf`, `len` | bytes sent or `-errno` |
| 93 | `recv` | `fd`, `buf`, `len` | bytes received or `-errno` |
| 94 | `shutdown` | `fd`, `how` | 0 or `-errno` |
| 95 | `kill` | `pid`, `signum` | 0 or `-errno`; only SIGSTOP/SIGCONT delivered at R73 |
| 96 | `sendto` | `fd`, `buf`, `len`, `dst_ip`, `dst_port` | bytes sent or `-errno`; UDP's first send path. Also usable by TCP — `dst_ip`/`dst_port` ignored on a connected socket. UDP arm honours the per-call peer by temporarily rewriting the socket row's peer_ip/peer_port around `udp_socket_send_body` and restoring on return, so a caller can sendto multiple peers on the same bound socket without an EISCONN refusal. R93.M2-004 (paideia-os #2052) landed. |
| 97 | `recvfrom` | `fd`, `buf`, `len`, `src_ip_out`, `src_port_out` | bytes received or `-errno`; UDP's first recv path. If `src_ip_out` / `src_port_out` are non-zero, writes 4 bytes each via KPTI-safe walker. Per-datagram-slot src tracking is DEFERRED; MVP reports the socket's stored peer_ip/peer_port (correct for a connected socket, approximation for a bound-not-connected multi-peer socket -- see `design/round-retrospectives/r93-closure.md` §Spec ambiguity 4). R93.M2-004 (paideia-os #2052) landed. |
| 98 | `getsockopt` | `fd`, `level`, `optname`, `optval_ptr`, `optlen_ptr` | 0 or `-errno`; `SO_REUSEADDR`/`SO_NONBLOCK`/`SO_ERROR`/`SO_TYPE` (level=`SOL_SOCKET`=1); `TCP_NODELAY` (level=`IPPROTO_TCP`=6). `SO_TYPE` derives from cap kind (`KIND_TCP_SOCKET`->`SOCK_STREAM`=1, `KIND_UDP_SOCKET`->`SOCK_DGRAM`=2). `SO_ERROR` reads and clears the row's so_error slot. R95.M1-002 (paideia-os #2077) landed. |
| 99 | `setsockopt` | `fd`, `level`, `optname`, `optval_ptr`, `optlen` | 0 or `-errno`; `SO_REUSEADDR`/`SO_NONBLOCK`/`TCP_NODELAY` set/clear bit in row's so_flags slot (informational MVP -- no bind-collision or blocking-recv semantics change today). R95.M1-001 (paideia-os #2076) landed. |
| 100 | `getpeername` | `fd`, `sockaddr_out` | 0 or `-errno`; writes 8-byte {ip[4] MSB-first, port[4] LE} record; requires state != CLOSED (TCP) or state == CONNECTED (UDP), else `-ENOTCONN`. R95.M2-001 (paideia-os #2078) landed. |
| 101 | `getsockname` | `fd`, `sockaddr_out` | 0 or `-errno`; writes 8-byte {ip[4], port[4]} record; for an unbound socket, ip fills from `_ipv4_my_ip` (single-interface tree) and port stays 0. R95.M2-002 (paideia-os #2079) landed. |
| 102 | `poll` | `fds_ptr`, `nfds`, `timeout_ms` | nready or `-errno`; fixed-size `fds` array (nfds cap 32, stride 8 bytes per Linux `pollfd`); `POLLIN`/`POLLOUT`/`POLLERR` readiness across TCP/UDP sockets. `nready > 0` or `timeout_ms == 0` short-polls without blocking; else registers waiter and calls `sched_block`. R95.M3-001 (paideia-os #2080) landed. R95.M3-002 (#2081) wired `poll_wake_check_and_clear` into `udp_socket_deliver_dgram`; TCP RX wake deferred (see round-retro). |
| 103 | `icmp_echo` | `dst_addr_ptr`, `seq`, `payload_ptr`, `payload_len`, `timeout_ms` | rtt_ns (>=0) or `-errno`; requires R_NET_PRIVILEGED_PROTOCOL (kernel-side check via `cap_check_r_net_privileged_protocol`). Loopback (dst 127.x.x.x or `_ipv4_my_ip`) is synchronous through the ICMP send path; off-box wire dispatch deferred pending real ARP + wait-for-reply plumbing. R100-PREP-003 (paideia-os #2009). |
| 104 | `pdxfs_txn_commit` | `cap_slot` | 0 or `-errno` / sentinel; commits the KIND_PDXFS_TXN behind `cap_slot` (writes JOP_COMMIT + BD_OP_FLUSH via `pdxfs_txn_commit_wal`, transitions OPEN → COMMITTED via `pdxfs_txn_row_transition`, bumps `PXT_ST_COMMITS`). `-EBADF` on a bad cap slot; `-EACCES` when another task holds it (`design/kernel/pdxfs-syscalls.md` §4); underlying journal / transition sentinels forwarded verbatim. A commit that lands frees the row and empties the slot (`pdxfs_txn_slot_close`); a refused one keeps both, so the holder can abort. R90-XREPO.010.M1-003 (paideia-os #2111). |
| 105 | `pdxfs_txn_abort` | `cap_slot` | 0 or `-errno` / sentinel (as 104, `-EACCES` included); aborts the KIND_PDXFS_TXN behind `cap_slot` (writes JOP_ABORT via `pdxfs_txn_abort_wal`, transitions OPEN → ABORTED, replays the undo records newest first, bumps `PXT_ST_ABORTS`). An abort that lands frees the row and empties the slot, as 104. R90-XREPO.010.M1-003 (paideia-os #2111). |
| 106 | `pdxfs_stat_by_inode` | `inode_no`, `out_stat_ptr` | 0 or `-errno`; populates a 32-byte record at `out_stat_ptr` with `{mode_bits, size_bytes, mtime_ns, ctime_ns}` for the tmpfs inode `inode_no`. `mode_bits` = `S_IFREG\|0o644` (`0x81A4`) for `VNODE_TYPE_REG`, `S_IFDIR\|0o755` (`0x41ED`) for `VNODE_TYPE_DIR`. `mtime_ns` = `_tick_count * 10_000_000` (matches UEJ convention). `ctime_ns` reserved zero. `-EFAULT` on bad `out_stat_ptr`; `-ENOENT` on OOR `inode_no` or unallocated slot. Blocks 3 of 6 columns in `ls -l` (mode/size/mtime). R90-XREPO.010.M1-002 (paideia-os #2110). |
| 107 | `pdxfs_undo_write` | `cap_slot`, `inode_no`, `offset`, `len`, `kbuf_ptr` | 0 or `-errno`; stages a pre-image snapshot (`[offset, offset+len)` of `inode_no`) into the KIND_PDXFS_TXN row named by `cap_slot`. Must be called BEFORE the corresponding mutation; on `sys_pdxfs_txn_abort` (sysno 105) the substrate replays every staged record in reverse order to restore each pre-image. Length bound `0 < len <= 4064`; per-row cap 32 records / 4 KiB. `-EBADF` on a bad cap slot; `-EACCES` when another task holds it; `-EINVAL` if the row is not OPEN or the substrate refuses (len bounds); `-ENOSPC` on per-row buffer or record-cap exhaustion. Body takes a KERNEL VA for `kbuf_ptr`: the dispatch shim performs the KPTI bounce for user callers (a bounded per-call kernel scratch), boot witnesses pass a `.rodata` pointer directly. Undo records live in kernel `.bss` at this landing — crash between undo_write and abort loses staged pre-images; folding into the PdxFS journal is deferred. Closes the I5 invariant for cp/mv/rm at the syscall layer. R90-XREPO.010.M1-004 (paideia-os #2112). |
| 108 | `display_enumerate` | `out_buf_va`, `out_buf_cap` | count of live display backends, or `-errno`. Writes at most `out_buf_cap/16` 16-byte records `{backend_kind (u64), row_id (u64)}` into `out_buf_va` via a body-owned KPTI-bounced scratch. Total count returned regardless of buffer capacity (POSIX-adjacent -- caller can grow buf and re-call). `-EFAULT` on bad `out_buf_va` (null pointer or walker fault). `-EINVAL` on `out_buf_cap % 16 != 0`. R105.M1-001 (paideia-os R105 landing). |
| 109 | `framebuffer_create` | `backend_cap_slot`, `width`, `height`, `fmt` | fresh KIND_FRAMEBUFFER cap_slot in [0..255] or `-errno`. Resolves `backend_cap_slot` -> KIND_DISPLAY_BACKEND row (kind gate); mints a transient KIND_MEMORY parent at cap slot 132, calls `kind_framebuffer_mint_simple`, publishes the resulting fb row_id into a fresh cap_table slot with rights = `R_FB_MAP` (0x001) only (per `design/graphics/authority-boundary.md`). `-EBADF` on bad backend cap; `-EINVAL` on `fmt != FB_FMT_BGRA8888` (1); `-ENOSPC` on full cap_table; `-EIO` on mint refusal. R105.M2-001 (paideia-os R105 landing). |
| 110 | `framebuffer_map` | `fb_cap_slot`, `user_va`, `len` | mapped kernel LFB VA (nonzero) or `-errno`. Requires `R_FB_MAP` (0x001) on the framebuffer cap. `user_va` and `len` are RESERVED for a future R106 mmap wire-in that maps the LFB into the caller's user PML4; at R105 the compositor consumes the returned kernel VA from ring-0. The caller becomes the framebuffer's one drawer until it releases the row (`cap_invoke` `FB_OP_RELEASE`) or the row is revoked (`design/drivers/fb-console.md`). `-EBADF` on kind mismatch; `-EACCES` on missing R_FB_MAP; `-EBUSY` while another drawer holds the framebuffer; `-EIO` on a bad row (`fb_row_map`). R105.M2-002 (paideia-os R105 landing). |
| 111 | `page_flip` | `pgfl_cap_slot`, `target_fb_slot_hint` | 0 or `-errno`. NON-BLOCKING submit against a KIND_PAGE_FLIP cap. Requires `R_FLIP_INVOKE` (0x001). Delegates to `pgfl_submit`. The `target_fb_slot_hint` arg is repurposed as the flip's pending_fb_slot; a params-block-ptr shape arrives with R106 once KIND_MODESET_TXN's atomic-commit path is wired. `-EBADF`, `-EACCES`, `-EAGAIN` (in-flight -- retry after a wait), `-EIO`. R105.M3-002 (paideia-os R105 landing). |
| 112 | `page_flip_wait` | `pgfl_cap_slot`, `timeout_ms` | 0 or `-errno`. Block the caller until the flip latches. Requires `R_FLIP_INVOKE` (0x001). Poll-then-block loop keyed by `sched_wait(SCHED_WAIT_PAGE_FLIP=2, row_id)`; waker is `pgfl_deliver_vblank` (called by simulated-tick / real-vblank / virtio-gpu completion). `timeout_ms` capped at 256 sched_wait iterations at this landing; a real deadline-scheduled timeout arrives with R106's timer-wheel wire-in. `-EBADF`, `-EACCES`, `-ETIMEDOUT`. R105.M3-003 (paideia-os R105 landing). |
| 113 | `display_hotplug_subscribe` | `hpch_cap_slot` | 0 or `-errno`. Attaches a KIND_HOTPLUG_CHANNEL cap to the HPD fanout. Requires `R_HPCH_SUBSCRIBE` (0x001). At R105 the fanout table IS `_hpch_table`, so the syscall's observable effect is validating the cap; the ISR path (`hotplug_channel_deliver`) iterates over every live row. `-EBADF` on kind mismatch or dangling row; `-EACCES` on missing right. R105.M4-002 (paideia-os R105 landing). |
| 114 | `volume_mint` | `vol_desc_va`, `vol_desc_len` | fresh KIND_VOLUME cap slot in [0..255] or `-errno`. Marshalling shim for the previously kernel-internal `volume_cap_mint_inner` primitive: walks the caller's 40..256-byte volume descriptor via user_ptr_ok + user_read_bytes_via_walk into a body-local scratch, parses `{magic="PDXVDSC1", device_slot, uuid_lo, uuid_hi, backend_kind=1}`, stages a transient KIND_MEMORY parent at cap slot 134, calls `volume_cap_mint_inner`, publishes the resulting row into a fresh cap_table slot with rights = `R_VOL_INVOKE | R_VOL_OBSERVE` (0x408). `-EFAULT` on bad user pointer / walker fault; `-EINVAL` on length OOR / magic mismatch / device_slot >= 256 / backend_kind != 1; `-ENOSPC` on full cap_table; `-EIO` on `volume_cap_mint_inner` refusal (folds `VOL_MINT_BAD_*` / `VOL_REGISTRY_FULL` into a single surface-level `-EIO`). Semantic validation of the superblock lives in libpdx-volume/pdxb_verify_superblock; this handler carries the marshalling only. R90-XREPO.LV11.M2-003 (paideia-os #2225) -- closes the SECTION 0 gap kind_volume.pdx §0 has named since R52.M5-001. |
| 115 | `semantic_send` | `schema`, `record_ptr`, `record_len` | 0 or `-errno`. Kernel-side substrate for the libpdx-semantic-pipe producer stub postui#42 currently short-circuits to `xor rax, rax; ret`. Copies `record_len` bytes from `record_ptr` (via `user_ptr_ok` + `user_read_bytes_via_walk`) into the next slot of a fixed 16-slot global ring (`_semantic_ring`, 4 KiB total, 256-byte stride: `schema u64` @+0, `len u64` @+8, `data [u8;240]` @+16); commits the header only after a successful walk-copy so a mid-copy `-EFAULT` leaves the previous slot header intact. Advances `_semantic_ring_head` modulo 16 on success -- overwrite-oldest ring policy (`PIPE_FULL` never fires at v1). `-EINVAL` on `record_len == 0` or `record_len > 240`; `-EFAULT` on bad `record_ptr` / walker fault. Schema is opaque to the kernel; caller-side schema whitelisting lives in libpdx-semantic-pipe. This is the PRODUCER-only landing -- the consumer (either `sys_semantic_recv` or a KIND_SEMANTIC_PIPE cap-invoke op) arrives in a follow-on round; the ring layout is stable so recv is additive (adds a tail cursor + wake-list without repacking). Sysno chosen as the first slot above `sys_volume_mint` (114); bounds check widened from 114 to 115 in the same edit. R107-M0-001 (paideia-os #2350). |
| 116 | `sched_wait_ns` | `ns` | always 0. Puts the calling task into `TASK_STATE_WAITING` for at least `ns` nanoseconds via a real timer-wheel entry (`SchedWaitNs.sched_wait_ns`, `sched/sched_wait_ns.pdx`) rather than a ring-3 busy-wait re-reading `sys_clock_read_ns` -- the pattern svc-compositor's `render_loop` used before this landing. Records `(SCHED_WAIT_TIMER_NS=3, 0, deadline=hpet_now_ns()+ns)` into the caller's TCB (`+448`/`+456`/new field `+480`) and calls `sched_block`; `sched_wait_ns_sweep`, wired into `int/exceptions.pdx handle_timer`'s per-tick path (every ~10 ms LAPIC tick, not gated like the TCP retransmit sweep), scans for expired deadlines and calls `sched_wake`. Wake latency is therefore bounded by one tick (~10 ms) past the requested `ns`, not exact -- acceptable for render pacing, not a hard-real-time guarantee. `ns == 0` returns immediately without blocking. `SCHED_WAIT_TIMER_NS` is 3, not 2, because `KindPageFlip`'s `SCHED_WAIT_PAGE_FLIP` (sysno 112's own wait key) already claims 2 against the same TCB fields. No user pointers -- `ns` is a plain duration, not a VA. COMP-IMPL-07 (Wave UUU, paideia-os compositor-substrate backtrack). |
| 122 | `openpty` | `rows`, `cols` | `master_fd \| (slave_fd << 8) \| (cap_slot << 16)` or `-errno`. Mints a KIND_PTY pair (`pty_cap_mint`, `kind_pty.pdx`) then allocates two fd_table slots (`fd_alloc`/`fd_set` x2) tagged with `kind_pty.pdx`'s PTY_FD_TAG (bit 15) instead of a vfs `vnode_idx`; wires both fd numbers back into the row (`pty_row_set_fds`). `-EINVAL` if `pty_cap_mint` refused (bad rows/cols in `[1,4096]`, row-pool or cap_table exhaustion -- all three collapse to one sentinel at the kind layer). `-EMFILE` if either `fd_alloc` has no free slot; on the slave-side failure the master's fd slot, the minted cap, and the pty row are all unwound before returning so no partial allocation leaks. Wave iota ι-02 (paideia-os pdxterm real-body wave). |
| 123 | `grantpt` | `master_fd` | 0 or `-EBADF`. Structural validity check only -- this kernel has no `/dev/pts` and no per-fd ownership model to grant, so `grantpt` confirms `master_fd` is a live PTY-tagged fd on the master side and no-ops otherwise (see `sys_grantpt.pdx`'s header for the full rationale). Wave iota ι-02. |
| 124 | `unlockpt` | `master_fd` | 0 or `-EBADF`. Byte-identical structural-validity posture to `grantpt` (123) -- `sys_openpty` hands back an already-open slave fd directly, so there is no lock to remove. Wave iota ι-02. |
| 131 | `pipe_edge_send` | `edge_cap`, `mem_cap` | 0, `-EAGAIN` (ring full), `-EBADF`, or `-EPERM` on a ring armed for credits (141) or bound as a boundary (145): those rings move cells only through their own calls. Needs `R_PE_SEND`; `mem_cap` must be a memory cap the caller owns. The cell holds the row with its generation. |
| 132 | `pipe_edge_recv` | `edge_cap` | `mem_cap` slot, `-EAGAIN`, `-EBADF`, or `-EPERM` on a boundary ring; `-EBADF` too when the row's generation moved since 131 or 143 queued it. On a credit ring the dequeue re-mints one credit and wakes a producer parked in 142. Needs `R_PE_RECV`. |
| 133 | `pipe_edge_mint` | `schema_id`, `role`, `rights` | cap slot owned by the caller, `-EINVAL`, `-ENOMEM` or `-EDQUOT` (`PE_QUOTA_ROWS`). Pipe-edge calls (131–134, 141–147, 149) act only on slots the caller owns; another task's slot reads as `-EBADF` (`design/ipc/wait-free-dataflow.md` §8.7). |
| 134 | `pipe_edge_bind` | `prod_cap`, `cons_cap` | 0, `-EBADF`, `-EINVAL` (the session-type gates of `pipe_edge_bind_byrow`) or `-EDQUOT` (`PET_QUOTA_RINGS`). Needs `R_PE_BIND` on both. |
| 139 | `power` | `op`, `arg` | 0 or `-errno`. `op` 1 powers the machine off (ACPI S5) and returns only on failure; `op` 2 grants power-off to the caller's live child `arg`. Authority is a KIND_POWER cap the caller owns, never ambient. Contract and errnos: `design/acpi/power-off.md`. |
| 140 | `fs_graph_walk` | `query`, `out_facts`, `out_cap` | TypedGraph walker word `(n << 32) \| status`, or `-errno` (non-zero low half either way). Answers a 32-byte `TGRQ` `child_of` query from the caller's cwd (`design/shell/typed-graph-traversal.md` §12 M7.2b); facts and names are staged in one kernel page, so `out_cap` is clamped to 4096. `-EINVAL` if `out_cap` < 64, `-EFAULT`, `-ENOMEM`. Needs `R_SYS_FS_READ`. |
| 141 | `slot_cap_arm` | `prod_cap`, `capacity` | `capacity` or `-errno`: arms the credit economy (`design/ipc/wait-free-dataflow.md` §8.7) on an empty producer ring. `-EINVAL` (capacity outside 1..16, boundary ring), `-EBUSY` (already armed, ring not empty, arm/disarm in progress). Needs `R_PE_BIND`. |
| 142 | `slot_cap_acquire` | `prod_cap`, `flags` | token or `-errno`. Parks until the consumer returns a credit; `flags` bit 0 returns `-EAGAIN` instead. `-EINVAL` once disarmed, `-EPIPE` once the consumer end is gone. Needs `R_PE_SEND`. |
| 143 | `slot_cap_send` | `prod_cap`, `token`, `mem_cap` | 0 or `-errno`: spends the token and enqueues `mem_cap` with its generation. `-EPERM` for a forged, replayed or spent token; `-EBADF` unless `mem_cap` is a memory cap the caller owns; `-EIO` if the ring disagrees with the economy. Needs `R_PE_SEND`. |
| 144 | `slot_cap_disarm` | `prod_cap` | 0 or `-errno`; outstanding tokens die and parked producers wake to `-EINVAL`. `-EBUSY` if an operation stays inside the economy. Needs `R_PE_BIND`. |
| 145 | `pipe_boundary_bind` | `prod_cap`, `cons_cap` | 0, `-EBADF`, `-EINVAL` or `-EDQUOT`: binds two edges (same gates as 134) as a boundary pair whose cells are codec frames (`src/kernel/core/cap/pipeline_edge_boundary.pdx`). Needs `R_PE_BIND` on both. |
| 146 | `pipe_boundary_send` | `prod_cap`, `frame`, `len` | 0, `-EAGAIN`, or `-errno`. The kernel copies the frame and refuses it with `-EBADMSG` unless `libpdx-pipeline-rt`'s decoder would accept it, including its LAM rules; `-EMSGSIZE` past 4088 bytes; `-EPERM` unless the ring is a boundary. Needs `R_PE_SEND`. |
| 147 | `pipe_boundary_recv` | `cons_cap`, `buf`, `buf_cap` | frame length, `-EAGAIN`, or `-errno`. `-EMSGSIZE` and `-EFAULT` leave the frame queued; `-EPERM` unless the ring is a boundary. Needs `R_PE_RECV`. |
| 148 | `tty_mode` | `fd`, `mode`, `arg`, `len` | previous mode (0 cooked, 1 raw) or `-errno`; `fd` must name the console tty (`-EBADF`, `-ENOTTY`). Raw (1): `arg` is a `clock_read_ns` deadline (0 = none) and `len` is 0; until the caller leaves raw, its reads of the tty skip the line discipline and echo, return as soon as bytes arrive, and fail with `-ETIMEDOUT` at the deadline. Other readers stay cooked; another task's raw request gets `-EBUSY`; sys_exit releases the holder's raw state. Cooked (0): `(arg, len)` are bytes the caller's raw reads returned, at most 256, in order; they are replayed through the line discipline ahead of later input. `-EINVAL` if they are not a subsequence of what raw reads returned (no input injection), `-EFAULT`. Code: `src/kernel/core/tty/read.pdx`. |
| 149 | `pipe_edge_handoff` | `op`, `a`, `b` | `op` 1 (`edge_cap`, `rights`): offers the edge to the caller's children with a subset of its rights, 0 withdrawing; needs `R_PE_BIND`; 0, `-EBADF` or `-EINVAL`. `op` 4 (`edge_cap`, `pid`): addresses the offer to child `pid`; 0, `-EBADF`, `-ENOENT` (no offer) or `-ESRCH`. `op` 2 (`schema_id`, `role`): moves to the caller an endpoint its live parent offered and addressed to it, with the offered rights, and returns the slot; the row's generation moves, so the offerer's handles stop resolving; `-EAGAIN` while a matching offer is not yet addressed, `-EDQUOT` (`PE_QUOTA_ROWS`) when the row would move into a full account (the offer stays), else `-ENOENT`. `op` 3 (`edge_cap`): releases an edge the caller owns as its exit would; 0 or `-EBADF`. Any other `op` is `-EINVAL`. The pipe-edge case of 155, kept until its callers move. |
| 150 | `mem_grant` | `op`, `a`, `b` | `op` 1 (`len`, 0): reserves `len` bytes of frames and returns the base of a fresh demand-zero range in the caller's address space; each page is mapped zeroed, writable and NX on first touch. `-EINVAL` (`len` 0 or past one slot, `b` not 0), `-EDQUOT` past `MEM_GRANT_TASK_PAGES` live pages, `-ENOSPC` past `MEM_GRANT_SLOTS` grants, `-ENOMEM` when the free frames cannot cover it. `op` 2 (`base`): releases that grant and returns how many pages it had touched, or `-EINVAL`. A grant is not inherited by fork and ends with its address space (exit, execve). `design/kernel/frame-alloc-demand-zero.md`. |
| 151 | `vol_header` | `vol_slot`, `buf`, `len` | `PDXB_SB_HEAD_BYTES` (276): copies superblock [0, 276), magic through the key slot, of the volume `vol_slot` names, read from its device, into `buf`. The gate is `sys_mount`'s (`sys-mount-abi.md` §2.6): `-EBADF` unless `vol_slot` is a live `KIND_VOLUME` with `R_VOL_INVOKE`; the handle is its own authority. `-EINVAL` (`len` < 276), `-EFAULT`, `-EIO` (the read failed, or no PDXB magic). The head is public: the DEK in it is wrapped (`design/pdxfs/keyd-protocol.md`). Needs `R_SYS_MOUNT`. `src/kernel/core/syscall/handlers/sys_vol_header.pdx`. |
| 152 | `dek_scrub` | `vol_slot` | the number of `KIND_DEK` rows scrubbed, 0 to `DEK_MAX`: every row sealed for the volume `vol_slot` names, so an unlock whose mount failed leaves no key behind. The gate is 151's. `-EBADF` as for 151; `-EBUSY` while the volume is mounted, a draining lazy unmount included, since its umount scrubs them. Needs `R_SYS_MOUNT`. `design/pdxfs/sys-dek-seal-abi.md` §12; `src/kernel/core/syscall/handlers/sys_dek_scrub.pdx`. |
| 153 | `root_pivot` | `vol_slot` | 0: the volume `vol_slot` names becomes `/`, once per boot. The caller must own a `KIND_ROOT_PIVOT` cap with `R_ROOT_PIVOT` (found by owner, not named), else `-EPERM`; only a T1 image's `KSVC_ROOT_PIVOT` or a T0 image's sidecar mints one. The volume gate is 151's (`-EBADF`, `-EACCES`), and `-EACCES` too unless the volume is the root the boot chose (`pdxb_boot_volume_row`). `-ENOKEY` unless keyd's K_blk row is live (`pdxb_crypt_armed`), so a plaintext volume is refused; `-EINVAL` unless `sys_mount` mounted and bound it and it is not draining; `-EBUSY` once a root is designated, by the boot or an earlier pivot. Tasks whose cwd is the old root move to the new one. Needs `R_SYS_MOUNT`. `design/pdxfs/encrypted-root-designation.md`; `src/kernel/core/syscall/handlers/sys_root_pivot.pdx`. |
| 154 | `cspace_op` | `op`, `a`, `b` | Operations on the caller's own cspace; `a` is an index of it (`design/capabilities/per-task-cspace.md`). `op` 1 CLOSE (`a`): 0; a stale handle is cleared too, and a row the caller owns is revoked once no other index names it. `op` 2 DUP (`a`, `flags`): a new index for the same row; `-EPERM` for a linear kind. `op` 3 NARROW (`a`, `rights`): a new index for a derived row with `rights`, which must be a non-empty subset of the row's (`-EINVAL`); `-EPERM` unless the caller owns the row and its kind is not revoked per kind. `op` 4 FLAGS (`a`, `flags`): the previous flags; `H_INHERIT` (1) on a linear kind is `-EPERM`. `op` 5 INFO (`a`): kind [15:0], rights [47:16], flags [55:48]. `op` 6 KEEP (`a`, `b`): `H_EXEC_KEEP` set on exactly the indices bits of `a` (0..63) and `b` (64..127) name and cleared on every other; the count kept; a listed empty index keeps nothing. `flags` other than `H_INHERIT` and `H_EXEC_KEEP` (2), or another `op`, is `-EINVAL`; `-EBADF` when `a` names no live row, `-ENOSPC` when the cspace is full, `-ENOMEM` when no row is free, `-EOPNOTSUPP` in kernel context. `src/kernel/core/cap/cspace_op.pdx`. |
| 155 | `cap_grant` | `op`, `a`, `b` | 149 for every kind (`design/capabilities/per-task-cspace.md` §How caps move). `op` 1 OFFER (`slot`, `rights`): the row, which the caller must own (`-EPERM`), narrows to `rights`, a non-empty subset (`-EINVAL`), and is offered to nobody; 0. `op` 4 ADDRESS (`slot`, `pid`): names `pid`'s live incarnation, (pid, generation), as the one taker; 0, `-ENOENT` (nothing offered) or `-ESRCH`. `op` 3 WITHDRAW (`slot`): 0 or `-ENOENT`. `op` 2 TAKE (`pid`, `kind` or 0): the caller's slot for the lowest row `pid`'s live incarnation offered and addressed to the caller; the row becomes the caller's and its generation moves, so the offerer's handles stop resolving. `-EAGAIN` while a match is not yet addressed, `-EDQUOT` for a pipe edge into a full account (the offer stays), `-ESRCH` for no live `pid`, else `-ENOENT`. A row's offer ends with any move of its generation. `-EBADF` when `slot` names nothing; another `op` is `-EINVAL`. `src/kernel/core/cap/cap_grant.pdx`. |
| **517** | **`cwd_resolve`** | `path_ptr`, `abs_out_ptr`, `abs_out_cap` | strlen (excl. NUL) or `-errno`; realpath primitive for the mv/rm/cp satellite consumers. Resolves the caller's path (absolute OR relative — relative anchors at `[_current_tcb + TASK_OFF_CWD]` per `design/user/cwd-semantics.md`) via `mount_root_vnode` + `path_resolve` + a parent-chain walk composing the canonical absolute form (leading `/`, `_vnode_name_table` components joined by `/`), writing the NUL-terminated result to `abs_out_ptr` (up to `abs_out_cap` bytes). Returns strlen (excluding NUL). Body takes KERNEL VAs (dispatch shim does the KPTI bounce for user callers, matching `sys_pdxfs_undo_write`'s split). `-ENOENT` if the path does not resolve or no root mounted; `-ERANGE` if the composed path + NUL exceeds `abs_out_cap` or the parent-chain walk exceeds `SYS_CWD_RESOLVE_MAX_DEPTH=32`; `-EFAULT` (dispatch-shim only) if either user pointer is refused. The `path_len_hint` field the earlier design skeleton proposed was dropped — the walker sizes the path via NUL. R90-XREPO.010.M1-007 (paideia-os #2115). |
| **527** | **`pdxfs_fault_inject`** | `class` | 0 or `-errno`; arms/disarms a PdxFS fault-injection class. `class` = 0 disarms; 1..4 arm one of `WAL_WRITE_FAIL` / `INODE_ALLOC_FAIL` / `EXTENT_ALLOC_FAIL` / `UNDO_APPEND_FAIL`. Single-shot: the arm is consumed by the next traversal of the named hook site (`wal_append` / `tmpfs_inode_alloc` / `tmpfs_write` pre-`phys_alloc` / `pdxfs_txn_undo_append`). Refused with `-EPERM` when the boot flag `_pdxfs_fault_enabled` is 0 (release-build gate; see `design/kernel/pdxfs-fault-inject.md` §3), refused with `-EINVAL` when class > 4. Dispatch is an explicit early check ahead of the linear switch bounds gate — the sysno sits far above the 0..107 core range, chosen out-of-band by the mv/rm design docs to preserve the tightly-packed low band. R90-XREPO.010.M1-005 (paideia-os #2113). |

Syscalls 96 and 97 (`sendto` / `recvfrom`) LANDED in R93.M2-004
(paideia-os #2052) per the table rows above. Sysnos 98..102 (the
socket option/name/poll block) landed in R95 (paideia-os
#2076..#2080); the R95 landing is documented per row above and in
`design/round-retrospectives/r95-closed.md`. Sysno 103
(`sys_icmp_echo`) landed in R100-PREP-003.

Sysnos **517** and **527** are **out-of-band** allocations by the
R90-XREPO.010 wave (`design/round-retrospectives/r90-xrepo-wave3-plan.md`
§2). Both slot numbers were chosen above the tightly-packed 0..103 core
range so no future contiguous allocation displaces them. Sysno 517
(`sys_cwd_resolve`) is the mv/rm/cp satellite consumers' realpath
primitive; the cwd resolution semantics are frozen (Option A) by
`design/user/cwd-semantics.md`, and the body landed with
R90-XREPO.010.M1-007 (paideia-os #2115). Sysno 527
(`sys_pdxfs_fault_inject`) landed with R90-XREPO.010.M1-005.

Sysno 103 (`sys_icmp_echo`) is placed one slot above the reserved
96–102 range rather than at 96 itself: displacing an already-documented
reservation for a preceding milestone (R91's `sendto`) would break the
one-to-one map the R91–R99 wave assumes. Choosing the first slot ABOVE
the reserved band preserves that map and is the same "IDs are
negotiable" latitude R53.M2-001 exercised when `mount`/`umount` moved
from 73/74 → 75/76 after 74 was pre-claimed by #1675.

Sysnos 104 (`sys_pdxfs_txn_commit`) and 105 (`sys_pdxfs_txn_abort`)
occupy the two slots immediately above `sys_icmp_echo` for the same
reason: displacing 96–102 would break the R91–R99 one-to-one map, and
placing them adjacent to `sys_pdxfs_txn_open` (sysno 70) would clash
with the existing sibling reservations (71 = `sys_pdxfs_open`, 72 =
`sys_pdxfs_dir_readnext`, 73 reserved for a future `sys_pdxfs_file_
close`). The two are grouped by lifecycle (`open` → `commit` / `abort`)
in this design table's discussion rather than by numeric adjacency in
the dispatch switch; kernel dispatch grouping stays contiguous with the
last allocated sysno.

Sysno 106 (`sys_pdxfs_stat_by_inode`) occupies the first slot above the
`104`/`105` txn lifecycle pair for the same reason those two chose 104
and 105 — the 96–102 R91–R99 reservation stays intact, and grouping
the R90-XREPO.010 pdxfs primitives above `sys_icmp_echo` keeps the
dispatch switch's contiguous-with-last-allocated-sysno discipline
unbroken. Together with `sys_pdxfs_open` (sysno 71) and
`sys_pdxfs_dir_readnext` (sysno 72), sysno 106 gives the ring-3
directory-listing wave three of the six columns `ls -l` needs
(mode/size/mtime); owner/group/nlink land in future evolutions of the
`sys_pdxfs_stat_by_inode` output record shape.

Sysno 107 (`sys_pdxfs_undo_write`) occupies the first slot above
`sys_pdxfs_stat_by_inode` (106) under the same rule — contiguous-with-
last-allocated inside the linear switch chain, the 96–102 R91–R99
reservation intact. Grouped by role with the txn lifecycle (open/commit/
abort/undo_write) in `design/kernel/pdxfs-syscalls.md` §3, dispatched
contiguously with sysno 106 in the switch. The 5-argument body is the
first PdxFS handler that takes more registers than the 3-arg SysV shim
family (`sys_open` / `sys_read` / `sys_stat`); the dispatch shim
handles the KPTI bounce for the user `kbuf_ptr` and shuffles all five
args into SysV order before the body call.

Numbering intentionally tracks Linux for the common core (0–3, 32, 39,
56, 59, 60, 61) to keep future userland ports mechanical. `12` is
repurposed from Linux `brk` for the paideia-os debug channel and is a
stable divergence. All other numbers (13, 40–43, 70+) diverge freely
from Linux — the paideia-os ABI is not a POSIX ABI.

## Walker length hint semantics

Every syscall that takes a `path_len_hint` (chdir/stat/mkdir/rmdir/
unlink/rename) treats it as a **walker CAP**, not an exact strlen: the
kernel copies up to `min(hint, 255)` bytes from user VA until it sees
NUL. Callers pass 255 (or any bound larger than the actual path). See
`src/user/rm.pdx` header for the convention.

`getcwd` reverses the direction: `cap` is the output-buffer size; the
kernel writes at most `cap` bytes ending in NUL and returns strlen.

## Errno Constants

Negative return values encode errno:

| Value | Symbol | Meaning |
|-------|--------|---------|
| -1 | `EPERM` | Operation not permitted |
| -2 | `ENOENT` | No such file or directory |
| -5 | `EIO` | I/O error |
| -9 | `EBADF` | Bad file descriptor |
| -11 | `EAGAIN` | Try again |
| -12 | `ENOMEM` | Out of memory |
| -14 | `EFAULT` | Bad address (user pointer invalid) |
| -16 | `EBUSY` | Resource busy |
| -20 | `ENOTDIR` | Not a directory |
| -22 | `EINVAL` | Invalid argument |
| -38 | `ENOSYS` | Syscall not implemented / unknown number |
| -74 | `EBADMSG` | Malformed message |
| -90 | `EMSGSIZE` | Message too long |

Any syscall number not listed in the table above returns `-ENOSYS`
(-38).

## References

- #536 — R15.M4 kernel dispatch table (original freeze).
- #1582 — R30 sys_clock_read_ns (66) + sched_setaffinity/getaffinity/reserve_lpe_class (67/68/69) dispatch block.
- #1790 — R56.M3-001 VFS metadata block (77–82).
- #1799 — R57.M4-003 sys_taskinfo (83) initial 32-byte record.
- #1817 — R60.M7-002 sys_taskinfo record widened 32→64 bytes (three u64 fields appended).
- #1800 — R57.M4-004 sys_mountinfo (84).
- #1955/#1956 — R86.M1 sys_chdir (85) / sys_getcwd (86).
- #1927 — R72.M1-005 TCP socket API block (87–94).
- #1938 — R73.M1-001 sys_kill (95).
- #2003 (R90-XREPO.009) — first refresh through sysno 95.
- #2009 (R100-PREP-003) — sys_icmp_echo (sysno 103).
- #2076..#2085 (R95) — socket API polish + poll block (sysnos 98..102)
  plus R_SOCKET_READ/WRITE/LISTEN/CONNECT rights bits threaded through
  every socket handler. See
  `design/round-retrospectives/r95-closed.md`.
- #2043..#2059 (R93) — DHCP client + UDP socket integration + DNS
  resolver stub + boot witness. See
  `design/round-retrospectives/r93-closure.md`. #2052 landed sysnos
  96 (`sendto`) and 97 (`recvfrom`); other issues in the wave carry
  no new sysnos.
- #2109..#2116 (R90-XREPO.010) — the R42 PdxFS syscall substrate wave.
  #2109 landed the KIND_PDXFS_FILE `PFF_OP_READ_BYTES` op (cap-invoke
  path; no new sysno). #2110 landed sysno 106
  (`sys_pdxfs_stat_by_inode`). #2111 landed sysnos 104 / 105
  (`sys_pdxfs_txn_commit` / `sys_pdxfs_txn_abort`). #2112 landed sysno
  107 (`sys_pdxfs_undo_write`). #2113 landed sysno 527
  (`sys_pdxfs_fault_inject`). #2114 landed the real multi-entry
  readdir body on sysno 72 (existing sysno; no new number). #2115
  landed sysno 517 (`sys_cwd_resolve`) body — the witness stays
  partial pending a follow-on fix (see #2115 open state). #2116 is
  this refresh.
- R105 (paideia-os R105 landing) — the GUI syscall block.
  `sys_display_enumerate` (108), `sys_framebuffer_create` (109),
  `sys_framebuffer_map` (110), `sys_page_flip` (111),
  `sys_page_flip_wait` (112), `sys_display_hotplug_subscribe` (113).
  Co-lands KIND_PAGE_FLIP (0x1B0) and KIND_HOTPLUG_CHANNEL (0x1B1).
  See `design/round-retrospectives/r105-closure.md` and
  `design/graphics/authority-boundary.md`.
- R90-XREPO.LV11 (paideia-os #2223 / #2224 / #2225) — the libpdx-
  volume v1.1.0 kernel-side substrate wave. #2223 landed KIND_VOLUME_
  SNAPSHOT (0x1B3, cap-only, no new sysno); #2224 landed KIND_KEK
  (0x1B4, cap-only, no new sysno); #2225 landed `sys_volume_mint`
  (sysno 114) as the first slot above the R105 GUI block. The bounds
  check widened from 113 to 114 in the same edit. See
  `src/kernel/core/cap/kind_volume_snapshot.pdx`,
  `src/kernel/core/cap/kind_kek.pdx`, and
  `src/kernel/core/syscall/handlers/sys_volume_mint.pdx` for the
  landing details.
- R107-M0-001 (paideia-os #2350) — kernel-side substrate for
  libpdx-semantic-pipe. `sys_semantic_send` (sysno 115) as the first
  slot above `sys_volume_mint` (114); bounds check widened from 114
  to 115 in the same edit. Producer-only landing: 16-slot / 4 KiB
  global ring (`_semantic_ring`, 256-byte stride, schema+len header
  then 240-byte data area). Overwrite-oldest policy. Consumer
  (`sys_semantic_recv` or a KIND_SEMANTIC_PIPE cap-invoke op)
  deferred; the ring layout is intentionally stable so recv is
  additive. Unblocks postui#42 (`SEMANTIC_SEND_LIVE` flip 0->1 and
  stub body swap to `mov rax, 115; syscall; ret`).
- `design/kernel/pdxfs-syscalls.md` — consolidated PdxFS syscall
  reference produced by #2116.
- `design/round-retrospectives/r90-xrepo-010-substrate-live.md` —
  R90-XREPO.010 round-close retrospective.
- `design/networking/r91-plan.md` §17 — reservation of 96–102 for the
  R91–R99 networking wave (sendto/recvfrom/getsockopt/setsockopt/
  getpeername/getsockname/poll).
- `design/user/elf-lite-format.md` — user binary format that consumes
  this ABI.
