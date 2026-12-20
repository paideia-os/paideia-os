# src/kernel/boot/ap_trampoline.S — R18-M1-002 (paideia-os #761)
#
# AP boot trampoline: real-mode -> protected -> long mode -> jmp _ap_entry.
#
# Standalone module: assembled with `as --64`, linked with src/kernel/boot/ap_trampoline.ld
# to a fixed VMA of 0x8000, then `objcopy -O binary` produces a flat blob at
# build/ap_trampoline.bin. src/kernel/boot/ap_trampoline_embed.S `.incbin`s that blob
# into kernel .rodata.ap_trampoline. At boot, ap_trampoline_install (in
# src/kernel/core/smp/ap_trampoline_relocate.pdx) memcpys the blob to
# physical 0x8000 before ap_bring_up_all (src/kernel/core/smp/ap_launch.pdx)
# issues INIT-SIPI-SIPI with vector 0x08.
#
# On AP wake the CPU lands in real mode at CS:IP = 0x0800:0000 — physical
# 0x8000 — i.e., the first byte of _ap_trampoline_start. The blob is
# position-DEPENDENT: the linker resolves all intra-blob references
# assuming runtime base 0x8000, so relocating to any other page requires
# re-linking. That contract is documented on ap_trampoline_install.
#
# GDT template mirrors src/kernel/boot/boot_stub.S verbatim: selectors 0x08 code32 /
# 0x10 data32 / 0x18 code64 / 0x20 data64. This is the trampoline's OWN
# GDT — the kernel GDT (src/kernel/boot/gdt.pdx) is not yet reachable
# from the AP until it loads a kernel PML4. #762 (per-CPU init) reloads
# the kernel GDT once _ap_entry is running under kernel address space.
#
# Parameter block (ApBoot.AP_PARAMS_VA / AP_PARAM_*): written once, before the first SIPI, and the
# same for every AP. What differs per AP is in its boot record, which the AP finds by its own APIC id;
# no AP reads a value written for another, however late it starts.
#
# tools/build.sh passes ApBoot's AP_TRAMPOLINE_PA, AP_PARAMS_VA, AP_PARAM_* and ApLaunch's AP_REC_* in
# with --defsym, so the block and the record search use the kernel's values, not copies; slots placed
# by .org cannot overlap or run backwards without failing the build.

.equ AP_SEL_CODE32, 0x08
.equ AP_SEL_DATA32, 0x10
.equ AP_SEL_CODE64, 0x18
.equ AP_SEL_DATA64, 0x20

.section .text, "ax", @progbits
.code16

.global _ap_trampoline_start
_ap_trampoline_start:
    jmp  ap_real_start

.org AP_PARAMS_VA - AP_TRAMPOLINE_PA
ap_params:
.org ap_params + AP_PARAM_PML4
ap_pml4_pa_slot:  .quad 0            # kernel PML4 (CR3 is loaded from the low 32 bits)
.org ap_params + AP_PARAM_ENTRY
ap_entry_slot:    .quad 0            # _ap_entry
.org ap_params + AP_PARAM_TABLE
ap_table_slot:    .quad 0            # boot records
.org ap_params + AP_PARAM_COUNT
ap_count_slot:    .quad 0            # records in use
.org ap_params + AP_PARAM_MISSES
ap_misses_slot:   .quad 0            # counter an AP with no record bumps before it parks

ap_real_start:
    cli
    cld

    # Flat real-mode data segments (ES/SS/etc = 0).
    xor  %ax, %ax
    mov  %ax, %ds
    mov  %ax, %es
    mov  %ax, %ss
    mov  %ax, %fs
    mov  %ax, %gs

    # Load 32-bit-aware GDT descriptor. `lgdtl` in .code16 emits the
    # data32 (0x66) prefix so LGDT interprets ap_gdt_ptr as 16-bit limit
    # + 32-bit base (matching how ap_gdt_ptr is laid out below).
    lgdtl ap_gdt_ptr

    # CR0.PE = 1.
    mov  %cr0, %eax
    or   $1, %eax
    mov  %eax, %cr0

    # Far jump to protected-mode code selector. `ljmpl` in .code16 emits
    # the data32-prefixed 5-byte far jump (0x66 0xEA off32 sel16).
    ljmpl $AP_SEL_CODE32, $ap_prot_start

.code32
ap_prot_start:
    # Reload 32-bit data segments.
    mov  $AP_SEL_DATA32, %ax
    mov  %ax, %ds
    mov  %ax, %es
    mov  %ax, %ss
    mov  %ax, %fs
    mov  %ax, %gs

    # CR3 <- kernel PML4 phys (patched by installer). 32-bit .code32 mov
    # to CR3 loads the low 32 bits and clears the upper 32 — safe here
    # because the boot PML4 (boot_stub.S) sits well below 4 GiB.
    mov  ap_pml4_pa_slot, %eax
    mov  %eax, %cr3

    # CR4.PAE | OSFXSR | OSXMMEXCPT, as boot_stub.S.
    mov  %cr4, %eax
    or   $0x620, %eax
    mov  %eax, %cr4

    # EFER.LME | EFER.NXE via MSR 0xC000_0080. NXE must match the BSP:
    # the shared tables map MMIO (e.g. the xAPIC page) NX, and with NXE
    # clear bit 63 is reserved, so the AP's first LAPIC read faults.
    mov  $0xC0000080, %ecx
    rdmsr
    or   $0x900, %eax
    wrmsr

    # CR0.PG | PE | WP (WP = bit 16; matches boot_stub.S rationale —
    # ring-0 honours R-only PTEs, prerequisite for CoW substrate).
    mov  %cr0, %eax
    or   $0x80010003, %eax
    and  $0xFFFFFFFB, %eax
    mov  %eax, %cr0

    # Far jump to long mode. Byte-encoded to sidestep any GAS surprise
    # around ljmp operand-size selection under mixed .code32/.code64
    # in a single .text — mirrors boot_stub.S's identical construct.
    .byte 0xEA
    .long ap_long_start
    .word AP_SEL_CODE64

.code64
ap_long_start:
    # Reload 64-bit data segments.
    mov  $AP_SEL_DATA64, %ax
    mov  %ax, %ds
    mov  %ax, %es
    mov  %ax, %ss
    mov  %ax, %fs
    mov  %ax, %gs

    # APIC id: CPUID.0BH:EDX (all 32 x2APIC bits) when leaf 0Bh reports a level, else CPUID.01H:EBX[31:24].
    xor  %eax, %eax
    cpuid
    cmp  $0xb, %eax
    jb   ap_id_legacy
    mov  $0xb, %eax
    xor  %ecx, %ecx
    cpuid
    test $0xffff, %ebx
    jz   ap_id_legacy
    mov  %edx, %esi
    jmp  ap_find
ap_id_legacy:
    mov  $1, %eax
    cpuid
    shr  $24, %ebx
    mov  %ebx, %esi

    # No stack yet, so the record search runs here.
ap_find:
    mov  ap_table_slot(%rip), %rdi
    mov  ap_count_slot(%rip), %rcx
ap_scan:
    test %rcx, %rcx
    jz   ap_miss
    cmp  AP_REC_APIC(%rdi), %rsi
    je   ap_found
    add  $AP_REC_BYTES, %rdi
    dec  %rcx
    jmp  ap_scan
ap_found:
    mov  AP_REC_STACK(%rdi), %rsp
    mov  ap_entry_slot(%rip), %rax
    call *%rax                       # _ap_entry(record, apic_id) does not return
    jmp  ap_park
ap_miss:
    mov  ap_misses_slot(%rip), %rax
    lock incq (%rax)
ap_park:
    cli
    hlt
    jmp  ap_park

# --------------------------------------------------------------------------
# Data: GDT.
# --------------------------------------------------------------------------

.align 8
ap_gdt:
    .quad 0                          # 0x00 null
    .quad 0x00CF9A000000FFFF         # 0x08 code32 (L=0, D=1)
    .quad 0x00CF92000000FFFF         # 0x10 data32
    .quad 0x00AF9A000000FFFF         # 0x18 code64 (L=1, D=0)
    .quad 0x00AF92000000FFFF         # 0x20 data64
ap_gdt_ptr:
    .word 5*8 - 1                    # limit (5 entries * 8 bytes - 1)
    .long ap_gdt                     # base (32-bit; linker resolves via VMA=0x8000+)

.global _ap_trampoline_end
_ap_trampoline_end:
