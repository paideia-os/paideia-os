# src/kernel/boot/boot_stub.S — 32-bit PVH bridge to 64-bit paideia-as kernel.
# Per Intel SDM Vol 3A §9.8.5 + Xen PVH ABI.

.section .note.PVH-boot, "a", @note
    .long 4                      # n_namesz
    .long 8                      # n_descsz (8 bytes for ELF64 image)
    .long 18                     # n_type = XEN_ELFNOTE_PHYS32_ENTRY
    .ascii "Xen\0"
    .quad _pvh_entry             # 64-bit address

# Where the UEFI stub enters, and the boot_env_t version that entry reads (src/boot/uefi_kload.pdx).
# e_entry cannot say it: that is _pvh_entry, 32-bit code. QEMU looks notes up by type alone and takes
# the first match, so this type must differ from 18.
.section .note.paideia, "a", @note
    .long 8                      # n_namesz
    .long 16                     # n_descsz
    .long 1                      # n_type
    .ascii "Paideia\0"
    .quad kernel_main_uefi
    .quad 1                      # BOOT_ENV_VERSION (src/boot/uefi_env.pdx)

.section .text.boot, "ax", @progbits
.code32

.global _pvh_entry
_pvh_entry:
    cli
    lgdt gdt32_ptr

    # PML4[0] = PDPT phys | RW | P (PDPT is 32-bit aligned, fits in low 32)
    movl $pdpt, %eax
    orl  $0x03, %eax
    movl %eax, pml4 + 0
    movl $0,   pml4 + 4

    # PDPT[0..3] = 1 GiB pages: PS | RW | P at 0/1/2/3 GiB, write-back. AHCI, virtio and ACPI still reach their memory
    # here, so it stays; a device range the kernel maps UC or WC is first retyped here to match (identity_retype in
    # core/mm/mmio_map.pdx), since the SDM leaves a page mapped with two memory types undefined.
    movl $0x00000083, pdpt + 0
    movl $0,          pdpt + 4
    movl $0x40000083, pdpt + 8
    movl $0,          pdpt + 12
    movl $0x80000083, pdpt + 16
    movl $0,          pdpt + 20
    movl $0xC0000083, pdpt + 24
    movl $0,          pdpt + 28

    # R13-m3-001 Phase 1 (#445): higher-half aliasing.
    # PML4[256] mirrors PML4[0] so VA 0xFFFF_8000_XXXX_XXXX resolves via
    # the same PDPT (identity map). Installs the mapping only; execution
    # remains at low VA. Phase 2 (#480) relocates kernel VMA.
    movl $pdpt, %eax
    orl  $0x03, %eax               # RW | P
    movl %eax, pml4 + (256 * 8)    # PML4[256].lo = PDPT phys | flags
    movl $0,   pml4 + (256 * 8) + 4  # PML4[256].hi = 0

    # CR3 <- pml4
    movl $pml4, %eax
    movl %eax, %cr3

    # CR4.PAE | OSFXSR | OSXMMEXCPT: without OSFXSR every SSE instruction is #UD, and ring-3 Rust
    # thunks (keyd's Argon2id) use SSE moves; XSAVE alone does not enable the legacy encodings.
    movl %cr4, %eax
    orl  $0x620, %eax
    movl %eax, %cr4

    # EFER.LME via MSR 0xC0000080
    movl $0xC0000080, %ecx
    rdmsr
    orl  $0x100, %eax
    wrmsr

    # CR0.PG | PE | WP | MP, EM clear (WP = bit 16, enforces R-only PTEs from ring 0 — required for CoW)
    movl %cr0, %eax
    orl  $0x80010003, %eax
    andl $0xFFFFFFFB, %eax
    movl %eax, %cr0

    # Far jump to 64-bit code segment (selector 0x18)
    # In 32-bit code: ljmp opcode=0xEA, 4-byte offset, 2-byte selector
    # GAS .code32 requires us to explicitly encode this since .code32 inside .code64 context is tricky
    # Workaround: use .byte sequence for ljmp $0x18, $long_mode_trampoline
    .byte 0xEA                   # ljmp opcode
    .long long_mode_trampoline   # 32-bit offset (will be relocated)
    .word 0x18                   # 16-bit selector

.code64
long_mode_trampoline:
    # Reload data segments with 64-bit data selector 0x20
    movw $0x20, %ax
    movw %ax, %ds
    movw %ax, %es
    movw %ax, %ss
    movw %ax, %fs
    movw %ax, %gs

    # The PVH ABI passes the hvm_start_info PA in ebx; frame_seed.pdx reads the memory map from it.
    movabsq $_pvh_start_info_pa, %rcx
    movl %ebx, (%rcx)

    # Jump to paideia-as kernel entry
    # R14B-M3-000: absolute far jump — avoids R_X86_64_PC32 overflow
    # when kernel VMA (higher-half) is far from boot stub LMA (#489 split).
    movabsq $_start, %rax
    jmpq    *%rax

.section .rodata.boot, "a", @progbits
.align 8
gdt32:
    .quad 0                          # 0x00 null
    .quad 0x00CF9A000000FFFF         # 0x08 code32
    .quad 0x00CF92000000FFFF         # 0x10 data32
    .quad 0x00AF9A000000FFFF         # 0x18 code64 (L=1)
    .quad 0x00AF92000000FFFF         # 0x20 data64
gdt32_ptr:
    .word 5*8 - 1                    # limit
    .long gdt32                      # base (32-bit, flat zero-base GDT)

.section .rodata, "a", @progbits
.align 8

# R14B-M3-000c (#643): 64-bit absolute-address slot for boot PML4.
# Bridges cross-VA rip-refs from higher-half kernel .pdx code to low-VA
# .bss.boot pml4 (avoids R_X86_64_PC32 overflow once #489 splits VMA).
# Linker emits R_X86_64_64 here → filled with runtime absolute VA of pml4.
.global _pml4_addr
.align 8
_pml4_addr:
    .quad pml4

# R111.M1-003 (paideia-os #2355): 64-bit absolute-address slot for boot PDPT.
# Sibling of _pml4_addr immediately above. src/kernel/mm/bootstrap_pml4.pdx
# (UefiBootstrapPml4 module) reads this slot to populate PML4[0]/PML4[256]
# with the pdpt phys address on the UEFI boot path — the PVH path already
# initialises the same pml4/pdpt pair in .code32 above (movl $pdpt, %eax; ...
# movl %eax, pml4 + 0), where the low-32 VA reach lets it name pdpt directly.
# Under UEFI the installer runs from higher-half .text via kernel_main_uefi
# Phase 4d, so it cannot lea a low-VA symbol without an R_X86_64_64 slot to
# bridge the VA gap — same rationale _pml4_addr was introduced under.
# Linker emits R_X86_64_64 here → filled with runtime absolute VA of pdpt.
.global _pdpt_addr
.align 8
_pdpt_addr:
    .quad pdpt

# R49.M2-001 (#1573): ASCII-art boot banner.
# Emitted via uart_puts (RAW), never klog_s1 — the klog formatter prefixes
# every line with "TSC|cpu|level|SUBSYS|", which would shred the art.
# banner_msg below is deliberately left byte-identical: the literal line
# "PaideiaOS" is asserted in 20 expected/golden files, and goldens are
# ordered-subsequence checks, so the art is ADDED around it rather than
# replacing it.
.global banner_art
.align 8
banner_art:
    .ascii "================================================================\n"
    .ascii " ____          _      _        _          ___   ____  \n"
    .ascii "|  _ \\   __ _ (_)  __| |  ___ (_)  __ _  / _ \\ / ___| \n"
    .ascii "| |_) | / _` || | / _` | / _ \\| | / _` || | | |\\___ \\ \n"
    .ascii "|  __/ | (_| || || (_| ||  __/| || (_| || |_| | ___) |\n"
    .ascii "|_|     \\__,_||_| \\__,_| \\___||_| \\__,_| \\___/ |____/ \n"
    .ascii "\n"
    .ascii "  Capability-based post-quantum x86_64 microkernel\n"
    .ascii "  (C) 2026, Santiago Nunez-Corrales\n"
    .ascii "================================================================\n"
    .ascii "\0"

# B3-004: Banner string for kernel startup message
# #1761: round provenance stripped from runtime output per
# design/policy/output-provenance-strip.md.
.global banner_msg
.align 8
banner_msg:
    .ascii "PaideiaOS\n\0"

# R9-m1-002: IDT installation message
.global idt_ok_msg
.align 8
idt_ok_msg:
    .ascii "IDT OK\n\0"

# R13-m4-002: TSS installation message
.global tss_ok_msg
.align 8
tss_ok_msg:
    .ascii "TSS OK\n\0"

# R14B-M3-008 (#496): Higher-half execution witness.
.global hi_va_msg
.align 8
hi_va_msg:
    .ascii "HI VA FFFF8000\n\0"

# #723 (revert of #678): init is the initial ring-3 task; init forks+execs
# its children (shell, child_hello) via sys_execve. The shell-bypass shortcut
# landed in d9393d4 (#678) has been removed now that #554/#555/#671 land.
.global init_boot_ok_msg
.align 8
init_boot_ok_msg: .ascii "INIT BOOT OK\n\0"

# R17-M0-730 D10a (#730): /bin/child_hello tmpfs seed strings and markers.
# See design/kernel/r17-m0-730-d10-execve-complete.md §D10a.
.global bin_seed_name
.align 8
bin_seed_name: .ascii "bin\0"

.global child_hello_seed_name
.align 8
child_hello_seed_name: .ascii "child_hello\0"

.global bin_seed_ok_msg
.align 8
bin_seed_ok_msg: .ascii "BIN CHILD HELLO SEED OK\n\0"

.global bin_seed_fail_msg
.align 8
bin_seed_fail_msg: .ascii "BIN CHILD HELLO SEED FAIL\n\0"

# R17-M5-636 (paideia-os #636): /bin/sh tmpfs seed strings + markers.
# See design/kernel/r17-m5-636-shell-binary-seed.md.
.global sh_seed_name
.align 8
sh_seed_name: .ascii "sh\0"

.global bin_sh_seed_ok_msg
.align 8
bin_sh_seed_ok_msg: .ascii "BIN SH SEED OK\n\0"

.global bin_sh_seed_fail_msg
.align 8
bin_sh_seed_fail_msg: .ascii "BIN SH SEED FAIL\n\0"

# R17.M5 #638 (paideia-os): /bin/true tmpfs seed strings + markers.
# /bin/true is a trivial 2-syscall self-contained user binary
# (src/user/true.pdx) that emits "TRUE OK\n" then sys_exit(0). Seeded
# into /bin at boot alongside /bin/child_hello and /bin/sh, using the
# same vnode_cache_or_alloc pattern to avoid the #754 vnode conflation
# bug (see design/kernel/r17-m0-665-vnode-conflation-fix.md).
.global true_seed_name
.align 8
true_seed_name: .ascii "true\0"

.global bin_true_seed_ok_msg
.align 8
bin_true_seed_ok_msg: .ascii "BIN TRUE SEED OK\n\0"

.global bin_true_seed_fail_msg
.align 8
bin_true_seed_fail_msg: .ascii "BIN TRUE SEED FAIL\n\0"

# Wave β β-01 (paideia-os compositor QEMU bring-up): /bin/compositor_selftest
# tmpfs seed strings + markers. compositor_selftest is the compositor-module
# self-check user binary (src/user/compositor/selftest.pdx) -- calls
# buffer_age_rights_valid then emits "COMP INIT OK\n" or "COMP INIT FAIL\n"
# and sys_exit()s. Seeded into /bin at boot using the same vnode_cache_or_alloc
# pattern as bin_true_seed (design/kernel/r17-m0-665-vnode-conflation-fix.md).
.global compositor_selftest_seed_name
.align 8
compositor_selftest_seed_name: .ascii "compositor_selftest\0"

.global bin_compositor_selftest_seed_ok_msg
.align 8
bin_compositor_selftest_seed_ok_msg: .ascii "BIN COMPOSITOR SELFTEST SEED OK\n\0"

.global bin_compositor_selftest_seed_fail_msg
.align 8
bin_compositor_selftest_seed_fail_msg: .ascii "BIN COMPOSITOR SELFTEST SEED FAIL\n\0"

# R48-PREP-005.M2 (design/services/svc-elevate-broker-registration.md
# §4.M2): /bin/elevate_broker_daemon tmpfs seed strings + markers.
# Mirrors bin_true_seed's pattern (which mirrors bin_sh_seed / D10a's
# bin_child_hello_seed).
.global elevate_broker_daemon_seed_name
.align 8
elevate_broker_daemon_seed_name: .ascii "elevate_broker_daemon\0"

.global bin_elevate_broker_daemon_seed_ok_msg
.align 8
bin_elevate_broker_daemon_seed_ok_msg: .ascii "BIN ELEVATE BROKER DAEMON SEED OK\n\0"

.global bin_elevate_broker_daemon_seed_fail_msg
.align 8
bin_elevate_broker_daemon_seed_fail_msg: .ascii "BIN ELEVATE BROKER DAEMON SEED FAIL\n\0"

.global init_boot_fail_msg
.align 8
init_boot_fail_msg: .ascii "INIT BOOT FAIL\n\0"

# R61.M1-002/003 (#1821/#1822): tmpfs seed strings for the nine R57/R58/R60
# tool ELFs (ls, cat, ps, rm, mv, cp, mkdir, touch, dmesg), previously
# linked into build/user/*.elf but never reaching tmpfs. Mirrors
# bin_true_seed's name+ok+fail triple. OK messages omit the trailing
# newline: klog_emit_core (src/kernel/core/klog/emit.pdx step 12) always
# appends "\n\0" itself, and these are emitted via klog_s1_d1 (one
# decimal KV, k_bytes=image_len) rather than klog_s1, so the composer
# appends " bytes=<N>" before that trailing newline -- giving the exact
# wire line `bin seed ok -- file=/bin/<name> bytes=<N>`. Fail messages
# are emitted via plain klog_s1 (no KV) for the same reason.
.global ls_seed_name
.align 8
ls_seed_name: .ascii "ls\0"

.global bin_ls_seed_ok_msg
.align 8
bin_ls_seed_ok_msg: .ascii "bin seed ok -- file=/bin/ls\0"

.global bin_ls_seed_fail_msg
.align 8
bin_ls_seed_fail_msg: .ascii "bin seed fail -- file=/bin/ls\0"

.global cat_seed_name
.align 8
cat_seed_name: .ascii "cat\0"

.global bin_cat_seed_ok_msg
.align 8
bin_cat_seed_ok_msg: .ascii "bin seed ok -- file=/bin/cat\0"

.global bin_cat_seed_fail_msg
.align 8
bin_cat_seed_fail_msg: .ascii "bin seed fail -- file=/bin/cat\0"

.global ps_seed_name
.align 8
ps_seed_name: .ascii "ps\0"

.global bin_ps_seed_ok_msg
.align 8
bin_ps_seed_ok_msg: .ascii "bin seed ok -- file=/bin/ps\0"

.global bin_ps_seed_fail_msg
.align 8
bin_ps_seed_fail_msg: .ascii "bin seed fail -- file=/bin/ps\0"

.global rm_seed_name
.align 8
rm_seed_name: .ascii "rm\0"

.global bin_rm_seed_ok_msg
.align 8
bin_rm_seed_ok_msg: .ascii "bin seed ok -- file=/bin/rm\0"

.global bin_rm_seed_fail_msg
.align 8
bin_rm_seed_fail_msg: .ascii "bin seed fail -- file=/bin/rm\0"

.global mv_seed_name
.align 8
mv_seed_name: .ascii "mv\0"

.global bin_mv_seed_ok_msg
.align 8
bin_mv_seed_ok_msg: .ascii "bin seed ok -- file=/bin/mv\0"

.global bin_mv_seed_fail_msg
.align 8
bin_mv_seed_fail_msg: .ascii "bin seed fail -- file=/bin/mv\0"

.global cp_seed_name
.align 8
cp_seed_name: .ascii "cp\0"

.global bin_cp_seed_ok_msg
.align 8
bin_cp_seed_ok_msg: .ascii "bin seed ok -- file=/bin/cp\0"

.global bin_cp_seed_fail_msg
.align 8
bin_cp_seed_fail_msg: .ascii "bin seed fail -- file=/bin/cp\0"

.global mkdir_seed_name
.align 8
mkdir_seed_name: .ascii "mkdir\0"

.global bin_mkdir_seed_ok_msg
.align 8
bin_mkdir_seed_ok_msg: .ascii "bin seed ok -- file=/bin/mkdir\0"

.global bin_mkdir_seed_fail_msg
.align 8
bin_mkdir_seed_fail_msg: .ascii "bin seed fail -- file=/bin/mkdir\0"

.global touch_seed_name
.align 8
touch_seed_name: .ascii "touch\0"

.global bin_touch_seed_ok_msg
.align 8
bin_touch_seed_ok_msg: .ascii "bin seed ok -- file=/bin/touch\0"

.global bin_touch_seed_fail_msg
.align 8
bin_touch_seed_fail_msg: .ascii "bin seed fail -- file=/bin/touch\0"

.global dmesg_seed_name
.align 8
dmesg_seed_name: .ascii "dmesg\0"

.global bin_dmesg_seed_ok_msg
.align 8
bin_dmesg_seed_ok_msg: .ascii "bin seed ok -- file=/bin/dmesg\0"

.global bin_dmesg_seed_fail_msg
.align 8
bin_dmesg_seed_fail_msg: .ascii "bin seed fail -- file=/bin/dmesg\0"

# R64v2 (#1976/#1977): tmpfs seed strings for the three volume-tool
# satellite ELFs (mkfs.pdxfs, mount.pdxfs, umount.pdxfs). Mirrors the
# R61.M1-002/003 nine-tool block above verbatim -- same OK/fail message
# shape, same klog_s1_d1/klog_s1 emission convention. Symbol names swap
# the tools' literal "." for "_" (mkfs_pdxfs_seed_name, not
# mkfs.pdxfs_seed_name) since "." is not a valid label character; the
# tmpfs file NAME string itself keeps the real dotted filename.
.global mkfs_pdxfs_seed_name
.align 8
mkfs_pdxfs_seed_name: .ascii "mkfs.pdxfs\0"

.global bin_mkfs_pdxfs_seed_ok_msg
.align 8
bin_mkfs_pdxfs_seed_ok_msg: .ascii "bin seed ok -- file=/bin/mkfs.pdxfs\0"

.global bin_mkfs_pdxfs_seed_fail_msg
.align 8
bin_mkfs_pdxfs_seed_fail_msg: .ascii "bin seed fail -- file=/bin/mkfs.pdxfs\0"

.global mount_pdxfs_seed_name
.align 8
mount_pdxfs_seed_name: .ascii "mount.pdxfs\0"

.global bin_mount_pdxfs_seed_ok_msg
.align 8
bin_mount_pdxfs_seed_ok_msg: .ascii "bin seed ok -- file=/bin/mount.pdxfs\0"

.global bin_mount_pdxfs_seed_fail_msg
.align 8
bin_mount_pdxfs_seed_fail_msg: .ascii "bin seed fail -- file=/bin/mount.pdxfs\0"

.global umount_pdxfs_seed_name
.align 8
umount_pdxfs_seed_name: .ascii "umount.pdxfs\0"

.global bin_umount_pdxfs_seed_ok_msg
.align 8
bin_umount_pdxfs_seed_ok_msg: .ascii "bin seed ok -- file=/bin/umount.pdxfs\0"

.global bin_umount_pdxfs_seed_fail_msg
.align 8
bin_umount_pdxfs_seed_fail_msg: .ascii "bin seed fail -- file=/bin/umount.pdxfs\0"

.global keyd_seed_name
.align 8
keyd_seed_name: .ascii "keyd\0"

.global bin_keyd_seed_ok_msg
.align 8
bin_keyd_seed_ok_msg: .ascii "bin seed ok -- file=/bin/keyd\0"

.global bin_keyd_seed_fail_msg
.align 8
bin_keyd_seed_fail_msg: .ascii "bin seed fail -- file=/bin/keyd\0"

# Per-arity witness KV keys (k_cr2 … k_line) are defined once, in core/klog/keys.pdx.

# M1-003 (#685): Re-entrancy gate for klog_emit_core (accessible from high-half kernel code)
# M3-002 (#690): int3 breakpoint stub — emit breakpoint exception (vec 3)
.section .text, "ax", @progbits
.code64
.global fire_int3
fire_int3:
	.byte 0xcc           # int3 opcode
	ret

.section .bss, "aw", @nobits
.global _klog_in_progress_bsp
.align 8
_klog_in_progress_bsp: .skip 8

# In .data, not .bss: _start zeroes .bss after long_mode_trampoline has stored it. 0 on the UEFI path.
.section .data, "aw", @progbits
.align 8
.global _pvh_start_info_pa
_pvh_start_info_pa:
    .quad 0

.section .bss.boot, "aw", @nobits
.align 4096
.global pml4
pml4: .skip 4096
.align 4096
.global pdpt
pdpt: .skip 4096
