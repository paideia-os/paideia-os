# Real-hardware procedures: Lenovo ThinkPad T14 Gen 4

These are the checks QEMU cannot stand in for. The fingerprints below are named by the symbol that holds
the string and the file that defines it. Grep the capture log for the string that symbol holds.

## Equipment

- A ThinkPad T14 Gen 4 and a spare USB stick of at least 128 MiB.
- A USB-serial adapter and a DB-9 null-modem cable, connected through a USB-C dock that has a DB-9 port.
  The T14 has no serial header of its own. For wiring and alternatives, see
  [`design/boot/t14-hw-in-loop.md`](../../design/boot/t14-hw-in-loop.md) §3.
- An external USB keyboard.
- A Linux live USB, for fixture captures.

## BIOS setup

Press F1 at power-on to enter setup. Press F10 to save.

| Setting | Value | Why |
|---|---|---|
| Security → Secure Boot | Disabled | The loader's signature does not chain to a key the firmware trusts. |
| Startup → UEFI/Legacy Boot, CSM Support | UEFI Only, CSM off | The image boots only through `\EFI\BOOT\BOOTX64.EFI`. |
| Config → Storage → Intel VMD Controller | Disabled | The kernel halts if VMD is on (`tag_vmd_boot_refused`, `src/kernel/devices/vmd/vmd_detect.pdx`). |
| Fast Boot, where present | Disabled | USB ports must be powered and enumerated before the loader runs. |
| Startup → Boot Priority Order | USB HDD first | Instead, you can press F12 at the Lenovo splash each boot. |

## 1. Build and flash

```sh
bash tools/image/mkimage.sh build --fw-dir=<dir> --kernel=build/kernel.elf   # build/mvp/T14G4.img (+ .gz, .sha256)
bash tools/image/mkimage.sh verify
bash tools/hw/run-qemu-t14fidelity.sh              # QEMU pre-flight: same golden as the hardware run
```

The golden and the smokes in §4 read klog lines, which only the test image prints, so these steps put
`build/kernel.elf` on the stick. Without `--kernel`, `build` installs the product image, the one that ships.

`<dir>` holds `microcode/*.bin`, `gpu/guc_*.bin` and `gpu/huc_*.bin` from linux-firmware. Sourcing is
described in [`design/boot/esp-layout.md`](../../design/boot/esp-layout.md) §6. `--no-firmware` builds an
image for QEMU only.

Flash the stick. Writing to the wrong device destroys its data, so identify the stick first:

```sh
lsblk -o NAME,SIZE,TYPE,MOUNTPOINTS
for p in /dev/sdX?*; do sudo umount "$p" 2>/dev/null; done
sudo dd if=build/mvp/T14G4.img of=/dev/sdX bs=4M conv=fsync status=progress && sync
sudo head -c "$(stat -c %s build/mvp/T14G4.img)" /dev/sdX | sha256sum   # compare with T14G4.img.sha256
```

## 2. Capture the boot log

```sh
bash tools/hw/capture-t14-boot.sh [--device /dev/ttyUSB0] [--timeout 120]
```

1. Wait until the script tells you to power on.
2. Insert the stick and power on the T14. Press F12 and choose the USB entry.
3. The log is written to `tests/hw/T14G4-capture-<UTC>.log`, with every line timestamped.
4. The script scores the log against `tests/expected-t14-fidelity.golden`.

To score an existing log again, run `--replay <log>`. If no bytes arrive, check the BIOS setup, the TX/RX
wiring and `--device`.

Without a serial adapter, capture the netconsole instead (design/kernel/netconsole.md): cable this host to the
T14's Ethernet port, give this host the address 10.0.2.2/24 on that port, and add `--net` (UDP port 6666).
The kernel must have found the NIC: `netconsole off reason=` in the log means it did not, and only the
framebuffer console shows the boot.
Before DHCP the kernel sends from 10.0.0.2: allow it on that port (`sysctl net.ipv4.conf.<if>.rp_filter=0`).

## 3. Capture fixtures

Boot the Linux live USB on the T14. Then capture the ACPI tables:

```sh
mkdir -p /tmp/t14g4-acpi && cd /tmp/t14g4-acpi
for t in APIC MCFG FACP HPET DSDT /sys/firmware/acpi/tables/SSDT*; do
  t="${t##*/}"; sudo dd if="/sys/firmware/acpi/tables/$t" of="${t,,}.bin" bs=4096 status=none
done
mkdir dump && (cd dump && sudo acpidump -b) && mv dump/rsdp.dat rsdp.bin && mv dump/xsdt.dat xsdt.bin
sudo rm -r dump
sudo dmidecode -t 0 -t 1 > dmi.txt; uname -a > uname.txt
```

Sysfs exposes neither the RSDP nor the XSDT, so they come from `acpidump` (package `acpica-tools`).
`acpidump -b` writes every table to the working directory, named by its signature in lower case,
then the instance number when it is not zero, then `.dat`: `rsdp.dat`, `xsdt.dat`, `ssdt1.dat`
(`ApWriteToBinaryFile` in ACPICA's `source/tools/acpidump/apfiles.c`). Only the RSDP and XSDT are kept.

Then capture the PCI tree:

```sh
mkdir -p /tmp/t14g4-pci && cd /tmp/t14g4-pci
sudo lspci -vvv -mm -nn > lspci-verbose.txt; sudo lspci -tv > lspci-tree.txt
sudo lspci -xxx > lspci-configspace.txt; sudo lspci -xxxx > lspci-configspace-extended.txt
for d in /sys/bus/pci/devices/*/config; do
  sudo dd if="$d" of="config-$(basename "$(dirname "$d")").bin" bs=4096 count=1 status=none
done
sudo dmidecode -t 0 -t 1 > dmi.txt; uname -a > uname.txt
```

Before committing:

- Replace every `Serial Number`, `UUID` and `S/N` value with `XXXX`.
- Copy the files into `tests/kernel/acpi/fixtures/t14g4/` and `tests/kernel/pci/fixtures/t14g4/`.
- Run `bash tools/hw/parse-acpi-fixture.sh`. It checks each ACPI table's signature.
- Name the BIOS version in the commit (it is in `dmi.txt`). Capture again before each BIOS update.

## 4. Hardware smokes

Status as of 2026-12-20.

| Target | What to run | Pass fingerprint | Status |
|---|---|---|---|
| UEFI boot to shell | §1, then §2 | Every line of `tests/expected-t14-fidelity.golden`, in order | Not run on hardware. The stub loads `kernel.elf` and enters it; a refusal is printed on the screen as `paideia boot: FAIL ...`. |
| NVMe attach and first read | Boot as in §2 | `tag_nvme_attach_ok`, then `tag_nvme_smoke` (`src/kernel/core/klog/keys.pdx`) | Blocked by the boot row. NVMe I/O queues are not created at boot yet, so expect `tag_nvme_smoke_skip`. |
| xHCI and USB keyboard attach | Boot as in §2 with the external keyboard plugged in | `tag_xhci_attach_ok`, `tag_hid_kbd_attach_ok` (`keys.pdx`) | Blocked by the boot row. Key presses do not reach the shell yet: nothing calls the HID report path at runtime. |
| VMD refusal | Boot as in §2, first with VMD enabled, then disabled | Enabled: `tag_vmd_boot_refused`. Disabled: `tag_vmd_clear` (`src/kernel/devices/vmd/vmd_detect.pdx`) | Blocked by the boot row. |
| Panic readable on the panel | [`design/testing/panic-fb-photograph-recovery.md`](../../design/testing/panic-fb-photograph-recovery.md) §4 | A photo of `k_panic_fb_banner` and the ring dump between `k_panic_dump_begin` and `k_panic_dump_end` (`keys.pdx`), all legible | Blocked by the boot row, and nothing can trigger a panic from the shell. |
| ACPI fixture | §3 | `parse-acpi-fixture.sh` exits 0 with 6/6 tables present | Not captured: the fixture directory holds only its README. |
| PCI fixture | §3 | All files from §3 present. There is no checker yet. | Not captured. |

The hardware placeholders under `tests/kernel/` (`hw_smoke_*placeholder.pdx`, for example Bluetooth,
Wi-Fi, cameras, GPU, hotplug and the GUI terminal) have no row here. Nothing triggers them and they
define no fingerprint. Add a row when one of them gets a live caller and a pass fingerprint.
