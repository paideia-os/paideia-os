# QEMU command builder shared by tools/run-qemu.sh and tools/run-smoke.sh. Sourced, not run.
#
# qemu_cmd PROFILES SERIAL sets the array QEMU_CMD. PROFILES is a comma list whose names
# tools/smoke/modes.tsv documents; SERIAL is stdio, file:PATH or pipe:BASE. Inputs:
# QEMU_KERNEL and QEMU_MEM_MB, plus QEMU_NVME_IMG (nvme-blank), QEMU_AHCI_IMG (ahci-blank), QEMU_USB_IMG
# (usb-storage), QEMU_DISK_IMG (pdxb), QEMU_TPM_SOCK (tpm-crb: swtpm's control socket), QEMU_MONITOR (ps2-type:
# the socket to create), QEMU_ESP and QEMU_FIRMWARE from qemu_ovmf_args (uefi).
#
# Environment:
#   PAIDEIA_NIC=virtio|e1000e|rtl8139|none  NIC of the dev and net profiles (default virtio); a row's
#                                           nic-* profile wins over it
#   PAIDEIA_HOSTFWD=SPEC[,SPEC]             SLIRP hostfwd rules, e.g. tcp::5555-:5555
#   PAIDEIA_VGA=none|std|virtio             display adapter when the profile names none
#   PAIDEIA_KVM=0|1                         dev profile: 1 swaps -cpu max for -enable-kvm -cpu host
#                                           (smoke goldens assume TCG timing)
#   PAIDEIA_OVMF, PAIDEIA_OVMF_VARS         OVMF firmware (default: distro paths)

qemu_has() { [[ ",$1," == *",$2,"* ]]; }

# qemu_ovmf_args VARS_COPY: finds OVMF (PAIDEIA_OVMF and PAIDEIA_OVMF_VARS, else the distro
# paths) and sets QEMU_FIRMWARE. OVMF writes boot variables, so VARS is copied to VARS_COPY
# unless QEMU_DRY_RUN=1; a CODE image with no VARS beside it is a merged image.
# Returns 77 when no firmware is installed, 2 when PAIDEIA_OVMF names a missing file.
qemu_ovmf_args() {
    local c
    OVMF_CODE="${PAIDEIA_OVMF:-}" OVMF_VARS="${PAIDEIA_OVMF_VARS:-}"
    if [[ -n "${OVMF_CODE}" ]]; then
        [[ -f "${OVMF_CODE}" ]] || { echo "qemu: PAIDEIA_OVMF=${OVMF_CODE} does not exist" >&2; return 2; }
    else
        for c in /usr/share/OVMF/OVMF_CODE_4M.fd /usr/share/OVMF/OVMF_CODE.fd /usr/share/edk2/ovmf/OVMF_CODE.fd \
                 /usr/share/edk2-ovmf/x64/OVMF_CODE.fd /run/current-system/sw/share/OVMF/OVMF_CODE.fd \
                 /usr/share/qemu/OVMF.fd /usr/share/ovmf/OVMF.fd; do
            [[ -f "${c}" ]] && { OVMF_CODE="${c}"; break; }
        done
        [[ -n "${OVMF_CODE}" ]] || return 77
    fi
    if [[ -z "${OVMF_VARS}" && "${OVMF_CODE}" == *OVMF_CODE* ]]; then
        OVMF_VARS="$(sed -E 's/OVMF_CODE(_4M)?\.fd$/OVMF_VARS\1.fd/' <<< "${OVMF_CODE}")"
    fi
    if [[ -z "${OVMF_VARS}" || ! -f "${OVMF_VARS}" ]]; then
        QEMU_FIRMWARE=(-bios "${OVMF_CODE}")
        return 0
    fi
    [[ "${QEMU_DRY_RUN:-0}" == "1" ]] || cp "${OVMF_VARS}" "$1" || return 2
    QEMU_FIRMWARE=(-drive "if=pflash,format=raw,unit=0,file=${OVMF_CODE},readonly=on"
                   -drive "if=pflash,format=raw,unit=1,file=$1")
}

qemu_cmd() {
    local profiles="$1" serial="$2" vga="${PAIDEIA_VGA:-none}" nic="${PAIDEIA_NIC:-virtio}" fwd="" backend="" spec specs pc=0 opts=""
    QEMU_CMD=(qemu-system-x86_64)
    qemu_has "${profiles}" no-i8042 && opts=",i8042=off"

    if qemu_has "${profiles}" uefi; then
        # With S3 on, OVMF keeps ACPI NVS at 8-9 MiB, inside the kernel's range, and the stub refuses.
        QEMU_CMD+=(-machine "q35${opts}" -global ICH9-LPC.disable_s3=1 "${QEMU_FIRMWARE[@]}")
        # The IOMMU precedes every PCI device so that each one's interrupts go through it. TCG has no
        # x2APIC, and eim=on needs KVM's split irqchip, so only the x2apic profile asks for it.
        if qemu_has "${profiles}" x2apic; then
            [[ -r /dev/kvm ]] || { echo "qemu: the x2apic profile needs a readable /dev/kvm" >&2; return 2; }
            QEMU_CMD+=(-accel kvm,kernel-irqchip=split -cpu host -device "intel-iommu,intremap=on,eim=on")
        elif qemu_has "${profiles}" iommu; then
            QEMU_CMD+=(-device "intel-iommu,intremap=on,eim=off")
        fi
        QEMU_CMD+=(-drive "if=none,file=${QEMU_ESP},format=raw,id=hd0" -device virtio-blk-pci,drive=hd0)
    else
        QEMU_CMD+=(-kernel "${QEMU_KERNEL}" -device isa-debug-exit,iobase=0xf4,iosize=0x04)
        # q35 publishes an MCFG (ECAM); pc's bus is reached through ports 0xCF8/0xCFC. -nodefaults leaves only the row's devices.
        if qemu_has "${profiles}" q35; then
            QEMU_CMD+=(-machine "q35${opts}" -nodefaults)
        else
            pc=1
            [[ -z "${opts}" ]] || QEMU_CMD+=(-machine "pc${opts}")
        fi
    fi

    case "${serial}" in
        pipe:*) QEMU_CMD+=(-chardev "pipe,id=char0,path=${serial#pipe:}" -serial chardev:char0) ;;
        *) QEMU_CMD+=(-serial "${serial}") ;;
    esac
    QEMU_CMD+=(-display none)
    qemu_has "${profiles}" ps2-type && QEMU_CMD+=(-monitor "unix:${QEMU_MONITOR},server=on,wait=off")
    # exits: only a guest power-off may end the run, so a reset reboots instead of exiting.
    qemu_has "${profiles}" exits || QEMU_CMD+=(-no-reboot)
    # OVMF and its memory map want more RAM than the -kernel boots.
    if qemu_has "${profiles}" uefi; then
        QEMU_CMD+=(-m 512M)
    else
        # Smokes keep a powered-off guest paused for the log watcher; dev and exits let poweroff end QEMU.
        qemu_has "${profiles}" exits || qemu_has "${profiles}" dev || QEMU_CMD+=(-no-shutdown)
        QEMU_CMD+=(-m "${QEMU_MEM_MB}M")
    fi

    if qemu_has "${profiles}" dev; then
        case "${PAIDEIA_KVM:-0}" in
            0) QEMU_CMD+=(-cpu max) ;;
            1) [[ -r /dev/kvm ]] || { echo "qemu: PAIDEIA_KVM=1 but /dev/kvm is not readable" >&2; return 2; }
               QEMU_CMD+=(-enable-kvm -cpu host) ;;
            *) echo "qemu: PAIDEIA_KVM='${PAIDEIA_KVM}' invalid; expected 0 or 1" >&2; return 2 ;;
        esac
    elif qemu_has "${profiles}" cpu-max; then
        QEMU_CMD+=(-cpu max)
    fi
    qemu_has "${profiles}" smp && QEMU_CMD+=(-smp 4)
    qemu_has "${profiles}" smp8 && QEMU_CMD+=(-smp 8)
    qemu_has "${profiles}" nvme-blank && QEMU_CMD+=(
        -drive "file=${QEMU_NVME_IMG},if=none,id=nvme0,format=raw"
        -device "nvme,drive=nvme0,serial=deadbeef")
    # q35's own ICH9 AHCI takes the disk; its bus ide.0 is SATA port 0.
    qemu_has "${profiles}" ahci-blank && QEMU_CMD+=(
        -drive "file=${QEMU_AHCI_IMG},if=none,id=sata0,format=raw"
        -device "ide-hd,drive=sata0,bus=ide.0")
    # PDXB v1 refuses any LBA size but 4096; the fixed serial keeps the device grep-stable.
    if qemu_has "${profiles}" pdxb || qemu_has "${profiles}" pdxb-fresh || qemu_has "${profiles}" pdxb-enc; then
        QEMU_CMD+=(-drive "file=${QEMU_DISK_IMG},if=none,id=nvme0,format=raw"
                   -device "nvme,drive=nvme0,serial=PDXB0001,logical_block_size=4096,physical_block_size=4096")
    fi

    # A hub with one port drops every frame: the link is up and nobody answers.
    qemu_has "${profiles}" net-silent && backend="hubport,id=net0,hubid=0"
    # pc adds an e1000 and a std VGA of its own, which the kernel would enumerate: name none of them.
    if qemu_has "${profiles}" dev || qemu_has "${profiles}" net; then
        IFS=',' read -ra specs <<< "${PAIDEIA_HOSTFWD:-}"
        for spec in "${specs[@]}"; do [[ -n "${spec}" ]] && fwd+=",hostfwd=${spec}"; done
        backend="${backend:-user,id=net0${fwd}}"
        qemu_has "${profiles}" nic-e1000e && nic=e1000e
        qemu_has "${profiles}" nic-rtl8139 && nic=rtl8139
        case "${nic}" in
            none)    (( pc )) && QEMU_CMD+=(-nic none)
                     [[ -z "${fwd}" ]] || echo "qemu: hostfwd rules ignored because PAIDEIA_NIC=none" >&2 ;;
            e1000e)  QEMU_CMD+=(-netdev "${backend}" -device e1000e,netdev=net0) ;;
            virtio)  QEMU_CMD+=(-netdev "${backend}" -device virtio-net-pci,netdev=net0) ;;
            rtl8139) QEMU_CMD+=(-netdev "${backend}" -device rtl8139,netdev=net0) ;;
            *) echo "qemu: PAIDEIA_NIC='${nic}' invalid; expected virtio, e1000e, rtl8139 or none" >&2
               return 2 ;;
        esac
    elif (( pc )); then
        QEMU_CMD+=(-nic none)
    fi

    qemu_has "${profiles}" vga-std && vga=std
    qemu_has "${profiles}" vga-virtio && vga=virtio
    case "${vga}" in
        none) (( pc )) && QEMU_CMD+=(-vga none) ;;
        std) QEMU_CMD+=(-vga std) ;;
        virtio) QEMU_CMD+=(-vga none -device virtio-gpu-pci) ;;
        *) echo "qemu: PAIDEIA_VGA='${vga}' invalid; expected none, std or virtio" >&2; return 2 ;;
    esac
    if qemu_has "${profiles}" usb-kbd || qemu_has "${profiles}" usb-storage; then QEMU_CMD+=(-device qemu-xhci); fi
    qemu_has "${profiles}" usb-kbd && QEMU_CMD+=(-device usb-kbd)
    qemu_has "${profiles}" usb-storage && QEMU_CMD+=(
        -drive "file=${QEMU_USB_IMG},if=none,id=usbstick,format=raw"
        -device "usb-storage,drive=usbstick")
    # The none backend: the codec needs one, and a smoke must not open the host's sound server.
    qemu_has "${profiles}" intel-hda && QEMU_CMD+=(-audiodev none,id=snd0 -device intel-hda -device hda-duplex,audiodev=snd0)
    qemu_has "${profiles}" tpm-crb && QEMU_CMD+=(
        -chardev "socket,id=chrtpm,path=${QEMU_TPM_SOCK}"
        -tpmdev emulator,id=tpm0,chardev=chrtpm
        -device tpm-crb,tpmdev=tpm0)
    return 0
}
