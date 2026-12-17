#!/usr/bin/env bash
# Boot the built kernel under QEMU. Serial output goes to stdout.
#
# Extra args after the script name pass through to qemu-system-x86_64,
# e.g.: tools/run-qemu.sh -d int,cpu_reset
#
# Environment variables:
#   PAIDEIA_NIC=<e1000e|virtio|rtl8139|none>
#       Attach an emulated NIC to the guest. Default: virtio (R91.M5-002
#       #2030 -- superseding the earlier `none` default so the boot_r91_
#       nic_probe witness has a live NIC to attest against without every
#       invocation naming a PAIDEIA_NIC value explicitly).
#       - e1000e : -netdev user,id=net0[,hostfwd=<spec>...]
#                  -device e1000e,netdev=net0
#       - virtio : -netdev user,id=net0[,hostfwd=<spec>...]
#                  -device virtio-net-pci,netdev=net0
#       - rtl8139: -netdev user,id=net0[,hostfwd=<spec>...]
#                  -device rtl8139,netdev=net0
#       - none   : no NIC flags emitted (opt-in for bit-identical
#                  pre-R91 arg lists on non-network smokes).
#       R91.M2-004 introduced the switch itself with a `none` default so
#       R91-adjacent smokes could enable e1000e without perturbing other
#       modes; R91.M5-002 flips the default to `virtio` now that the
#       full three-NIC probe cascade + attach step lands (issue #2030).
#
#   PAIDEIA_HOSTFWD=<qemu-hostfwd-spec>[,<spec>...]
#       R94.M6-003 (paideia-os #2075). Adds SLIRP `hostfwd=` rules for
#       the boot_r94_tcp_offbox smoke and future off-box TCP witnesses
#       that need a specific forwarded port. Each spec is passed
#       VERBATIM as a `hostfwd=<spec>` fragment appended to the -netdev
#       user arg. When PAIDEIA_HOSTFWD is unset OR the empty string,
#       NO hostfwd fragment is emitted -- SLIRP works fine without one,
#       and the earlier `hostfwd=tcp::0-:0` seed was removed because
#       modern QEMU rejects it as "Bad guest port" (paideia-os #2222).
#       Ignored when PAIDEIA_NIC=none (a diag is printed to stderr and
#       the boot proceeds without networking). Example:
#           PAIDEIA_HOSTFWD='tcp::5555-:5555' tools/run-qemu.sh ...
#       yields:
#           -netdev user,id=net0,hostfwd=tcp::5555-:5555
#       Multiple specs may be comma-separated in a single
#       PAIDEIA_HOSTFWD value; each is expanded into its own
#       `hostfwd=<spec>` fragment. Example:
#           PAIDEIA_HOSTFWD='tcp::5555-:5555,tcp::8080-:80' ...
#       yields:
#           -netdev user,id=net0,hostfwd=tcp::5555-:5555,hostfwd=tcp::8080-:80
#
#   PAIDEIA_VGA=<std|virtio|none>
#       R101.M4-002 (paideia-os #2151). Attach an emulated display
#       adapter for the boot_r101_stdvga smoke and future GUI witnesses.
#       Default: `none` (bit-identical to pre-R101 boots so non-graphics
#       smokes keep their exact arg lists).
#       - std    : -vga std               (QEMU Bochs display, 0x1234/0x1111)
#       - virtio : -vga none -device virtio-gpu-pci  (deferred consumer:
#                                                     R103 virtio-gpu backend)
#       - none   : (no -vga / -device flags emitted; the R101 witness
#                   detects no Bochs device and takes the skip path)
#       Follows the PAIDEIA_NIC pattern above.

set -euo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel)"
KERNEL="${REPO_ROOT}/build/kernel.elf"

# R98.M3-001 (paideia-os #2104): --help. Consolidated networking-flag
# summary so a caller can discover PAIDEIA_NIC / PAIDEIA_HOSTFWD /
# PAIDEIA_NET_SMOKE from `tools/run-qemu.sh --help` without spelunking
# the header block. Pointer to design/networking/qemu-net-invocation.md
# for the full invocation catalogue.
if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    cat <<'HELPEOF'
tools/run-qemu.sh -- boot the built kernel under QEMU (serial -> stdout).

Usage: tools/run-qemu.sh [qemu args ...]

Networking environment variables:

  PAIDEIA_NIC=<e1000e|virtio|rtl8139|none>
    Attach an emulated NIC. Default: `virtio` (R91.M5-002 #2030). The
    dispatch cascade in src/kernel/core/net/nic_dispatch.pdx probes for
    all three; the driver whose PCI IDs match the -device attached here
    is the one that lands in the KIND_NIC row.

  PAIDEIA_HOSTFWD=<qemu-hostfwd-spec>[,<spec>...]
    `hostfwd=` fragments appended to the SLIRP -netdev argument
    (R94.M6-003 #2075). Comma-separated for multiple rules. When unset
    or empty, no hostfwd fragment is emitted at all -- SLIRP works
    fine without one (paideia-os #2222 has the history on why no
    placeholder rule is seeded here by default). Ignored when
    PAIDEIA_NIC=none (a diagnostic is printed to stderr). Example:
      PAIDEIA_HOSTFWD='tcp::5555-:5555' tools/run-qemu.sh ...
    Yields `-netdev user,id=net0,hostfwd=tcp::5555-:5555`.

  PAIDEIA_NET_SMOKE=<0|1>
    Read by tools/run-smoke.sh (NOT this script) as the opt-in gate for
    the networking-smoke lane -- boot_r91_nic + boot_r93_udp_dns +
    boot_r94_tcp_offbox refuse cleanly outside the lane (R98.M1-002
    #2101). The `boot_net_smoke` composite mode sets it for its child
    invocations. Setting it here has no direct effect on QEMU flags.

  COMPOSITOR_INIT=<0|1>
    Wave β β-01 (paideia-os compositor QEMU bring-up). `1` adds a
    `-fw_cfg name=opt/paideia/compositor_init,string=1` entry, reserved
    for a future guest-side runtime cmdline/fw_cfg parser (none exists
    yet). The compositor-module self-check itself (src/user/compositor/
    selftest.pdx, "COMP INIT OK" fingerprint) runs on every boot
    unconditionally regardless of this flag -- see the flag's own
    composition-site comment below for the full rationale. Default `0`.

  PAIDEIA_KVM=<0|1>
    Enable KVM hardware acceleration. Default: `0` (TCG software
    emulation, byte-identical to pre-PAIDEIA_KVM boots -- required for
    smoke-fingerprint stability). Set `1` for interactive work and
    tool-execution latency (5-20x speedup on syscall / branch-heavy
    userland like mkfs.pdxfs, libpdx-audit).
    - 0 : `-cpu max` (current default). TCG lacks TSC-DEADLINE, so the
          LAPIC init path takes the periodic-timer fallback that the
          R10 / R11 timer-witness fingerprints assert against.
    - 1 : `-enable-kvm -cpu host` (REPLACES `-cpu max`). Host CPU
          features pass through; TSC-DEADLINE becomes visible and the
          LAPIC uses it. THIS PERTURBS boot-timing / CPUID-derived
          fingerprints -- do NOT set this for smoke lanes. Requires
          /dev/kvm readable on the host (kvm-ok / ls /dev/kvm).

Full invocation catalogue (host prerequisites, SLIRP addressing, hostfwd
examples, IPv6 non-scope note): design/networking/qemu-net-invocation.md.

Extra positional args after any flag pass through verbatim to
qemu-system-x86_64: `tools/run-qemu.sh -d int,cpu_reset`.
HELPEOF
    exit 0
fi

if [[ ! -f "${KERNEL}" ]]; then
    echo "kernel not built; run tools/build.sh first" >&2
    exit 1
fi

# R91.M2-004 / R91.M5-002: compose optional NIC flags based on PAIDEIA_NIC.
# Default 'virtio' (R91.M5-002 #2030) gives the boot_r91_nic_probe witness
# a live NIC to attest against on every default boot. Opt-in `none` keeps
# QEMU's arg list bit-identical to pre-R91.M2-004 behavior for smokes that
# must not carry a NIC (rare -- most smokes tolerate the extra `-device`).
NIC_ARGS=()
# R94.M6-003 (paideia-os #2075) + paideia-os #2222: compose optional
# hostfwd fragments from PAIDEIA_HOSTFWD (comma-separated). Each spec
# is expanded into its own `hostfwd=<spec>` fragment; the result is a
# suffix (leading comma) appended to `user,id=net0`. When
# PAIDEIA_HOSTFWD is unset OR the empty string, NO hostfwd fragment is
# emitted -- the earlier `hostfwd=tcp::0-:0` seed was removed because
# modern QEMU rejects a 0-port spec as "Bad guest port". SLIRP works
# fine without any hostfwd rule.
HOSTFWD_SUFFIX=""
if [[ -n "${PAIDEIA_HOSTFWD:-}" ]]; then
    IFS=',' read -ra _paideia_hostfwd_specs <<< "${PAIDEIA_HOSTFWD}"
    for _spec in "${_paideia_hostfwd_specs[@]}"; do
        HOSTFWD_SUFFIX="${HOSTFWD_SUFFIX},hostfwd=${_spec}"
    done
    unset _paideia_hostfwd_specs _spec
fi

case "${PAIDEIA_NIC:-virtio}" in
    none)
        # PAIDEIA_NIC=none omits all -netdev / -device flags. When a
        # caller also set PAIDEIA_HOSTFWD, surface a diagnostic (the
        # hostfwd rule has nothing to attach to) but proceed rather
        # than error -- keeps `PAIDEIA_NIC=none` a hard override.
        if [[ -n "${PAIDEIA_HOSTFWD:-}" ]]; then
            echo "run-qemu.sh: PAIDEIA_HOSTFWD='${PAIDEIA_HOSTFWD}' ignored because PAIDEIA_NIC=none" >&2
        fi
        ;;
    e1000e)
        NIC_ARGS=(-netdev "user,id=net0${HOSTFWD_SUFFIX}" \
                  -device e1000e,netdev=net0)
        ;;
    virtio)
        NIC_ARGS=(-netdev "user,id=net0${HOSTFWD_SUFFIX}" \
                  -device virtio-net-pci,netdev=net0)
        ;;
    rtl8139)
        NIC_ARGS=(-netdev "user,id=net0${HOSTFWD_SUFFIX}" \
                  -device rtl8139,netdev=net0)
        ;;
    *)
        echo "PAIDEIA_NIC='${PAIDEIA_NIC}' invalid; expected one of: e1000e, virtio, rtl8139, none" >&2
        exit 2
        ;;
esac

# R101.M4-002 (paideia-os #2151): compose optional VGA flags based on
# PAIDEIA_VGA. Default `none` keeps pre-R101 arg lists byte-identical
# for every non-graphics smoke. `std` attaches the QEMU Bochs display
# (PCI 0x1234/0x1111) the R101 witness probes. `virtio` is reserved
# for the R103 virtio-gpu 2D backend; consumed by that landing.
VGA_ARGS=()
case "${PAIDEIA_VGA:-none}" in
    none)
        ;;
    std)
        VGA_ARGS=(-vga std)
        ;;
    virtio)
        VGA_ARGS=(-vga none -device virtio-gpu-pci)
        ;;
    *)
        echo "PAIDEIA_VGA='${PAIDEIA_VGA}' invalid; expected one of: std, virtio, none" >&2
        exit 2
        ;;
esac

# Wave β β-01 (paideia-os compositor QEMU bring-up): compose an optional
# fw_cfg entry based on COMPOSITOR_INIT. Follows the PAIDEIA_VGA pattern
# above: default `0` keeps every existing boot's arg list byte-identical.
#
# Guest-side consumption of this fw_cfg entry is RESERVED, not wired
# today -- this kernel has no runtime boot-cmdline/fw_cfg parser yet
# (src/kernel/boot/root_select.pdx's own header documents the identical
# gap for `root=UUID=...`, stubbed pending a future cmdline parser).
# The actual compositor-module self-check this wave adds
# (src/user/compositor/selftest.pdx, seeded + fork/exec'd from
# src/user/init.pdx unconditionally) runs on EVERY boot regardless of
# this flag -- it is cheap and has no daemon dependency per
# design/testing/compositor-qemu-smoke-plan.md §4 SSS-01, so gating it
# at runtime buys nothing today. COMPOSITOR_INIT=1 exists so (a) the
# Wave β boot-smoke fixture (tools/smoke/boot/compositor-smokes/
# boot_r113_compositor.sh) documents its intent explicitly rather than
# relying on undocumented always-on behavior, and (b) a future runtime
# cmdline/fw_cfg parser has a real, already-named guest-visible entry
# (`opt/paideia/compositor_init`) to consume without a run-qemu.sh
# change, exactly mirroring PAIDEIA_VGA=virtio's own "reserved for a
# future consumer" precedent.
COMPOSITOR_ARGS=()
case "${COMPOSITOR_INIT:-0}" in
    0)
        ;;
    1)
        COMPOSITOR_ARGS=(-fw_cfg "name=opt/paideia/compositor_init,string=1")
        ;;
    *)
        echo "COMPOSITOR_INIT='${COMPOSITOR_INIT}' invalid; expected 0 or 1" >&2
        exit 2
        ;;
esac

# PAIDEIA_KVM: opt-in KVM acceleration for interactive dev. Default 0
# (TCG + `-cpu max`) preserves byte-identical arg lists and boot-timing
# fingerprints for the smoke lanes -- R10/R11 witnesses assert against
# the TCG LAPIC-periodic path. When set to 1, we swap `-cpu max` for
# `-enable-kvm -cpu host` (NOT additive: `-cpu host` is only meaningful
# with KVM, and `-cpu max` under KVM is a warning). Refuse cleanly if
# /dev/kvm is unreadable rather than silently falling through to TCG.
ACCEL_ARGS=(-cpu max)
case "${PAIDEIA_KVM:-0}" in
    0)
        ;;
    1)
        if [[ ! -r /dev/kvm ]]; then
            echo "PAIDEIA_KVM=1 but /dev/kvm not readable; check host KVM setup or unset PAIDEIA_KVM" >&2
            exit 2
        fi
        ACCEL_ARGS=(-enable-kvm -cpu host)
        ;;
    *)
        echo "PAIDEIA_KVM='${PAIDEIA_KVM}' invalid; expected 0 or 1" >&2
        exit 2
        ;;
esac

# PVH ELF Note emitted by paideia-as PA10-001; QEMU -kernel works directly.
# Real bootloader integration (GRUB multiboot2 or Limine) is a Phase-12 work item.
# R10-m2-002 / R11-m1-002: default `-cpu max` under TCG lacks TSC-DEADLINE,
# so LAPIC init uses the periodic-timer fallback (see design/audit/entries/
# r10-timer-delivery-diagnosis-001.md). Interactive dev may opt into KVM
# via PAIDEIA_KVM=1 (see --help); that swaps to `-cpu host` and exposes
# TSC-DEADLINE, which perturbs the R10/R11 timer fingerprints -- smoke
# lanes must keep PAIDEIA_KVM unset.
exec qemu-system-x86_64 \
    "${ACCEL_ARGS[@]}" \
    -kernel "${KERNEL}" \
    -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
    -serial stdio \
    -display none \
    -no-reboot \
    -no-shutdown \
    -m 256M \
    ${NIC_ARGS[@]+"${NIC_ARGS[@]}"} \
    ${VGA_ARGS[@]+"${VGA_ARGS[@]}"} \
    ${COMPOSITOR_ARGS[@]+"${COMPOSITOR_ARGS[@]}"} \
    "$@"
