# cmdeck/bundle

Unified workspace, CMake superbuild, and host CLI toolchain for the **cmdeck** minimal bare-metal OS (`*.drv` + `*.app` + `*.nk`).

## SAST Tools

[![PVS-Studio](https://img.shields.io/badge/PVS--Studio-SAST%20Verified-01a8e5?style=for-the-badge)](https://pvs-studio.com/pvs-studio/?utm_source=website&utm_medium=github&utm_campaign=open_source)

[PVS-Studio](https://pvs-studio.com/pvs-studio/?utm_source=website&utm_medium=github&utm_campaign=open_source) - static code analyzer for Enterprise (C, C++, C#, Go, and Java) and Web (JS and TS) development.

## Repositories

| Repository | Role |
| :--- | :--- |
| [`cmdeck/kernel`](https://github.com/cmdeck/kernel) | Ring-0 microkernel (`x86_64` UEFI, `aarch64`, `riscv64`, `loongarch64`), `CMDECK_ABI`, signed `*.drv` loader, VFS, `NetStack` |
| [`cmdeck/drivers`](https://github.com/cmdeck/drivers) | Built-in and loadable `*.drv` drivers (USB/xHCI/MSC/HID, NVMe/VMD/AHCI, NICs, I2C-HID, GPUs, HDA/USB Audio) |
| [`cmdeck/sdk`](https://github.com/cmdeck/sdk) | Pure Ring-3 C++20 SDK and `cmdeck_add_app` helper for `*.app` executables |
| [`cmdeck/shell`](https://github.com/cmdeck/shell) | [`guikit`](https://github.com/guikit) Command Deck (`TTY2`), interactive text console (`TTY1`), and `:7777` JSON-RPC / atomic OTA server |
| [`cmdeck/apps`](https://github.com/cmdeck/apps) | First-party Ring-3 `*.app` programs and `*.nk` scripts |
| [`cmdeck/bundle`](https://github.com/cmdeck/bundle) | Flat CMake build orchestrator and host tools (`cmdeck_sign`, `cmdeck_mkusb`, `cmdeck_ctl`) |

## Host Tools

- **`cmdeck_sign`**: Signs ELF64 driver modules (`*.drv`) with Ed25519 (`DRVSIG01`) and verifies signatures.
- **`cmdeck_mkusb`**: Generates dual-partition GPT bootable USB images (`FAT32 ESP` `/boot` + `exFAT` `CMDECK_DATA` `/data`) with `cmdline.txt`, signed `*.drv` drivers, `*.app` programs, and `*.nk` scripts.
- **`cmdeck_ctl`**: Network control CLI for `discover`, `ping`, `info`, `hw`, `logs`, `state`, `screenshot`, `ls`, `cat`, `push`, `pull`, `exec`, `lsdrv`, `loaddrv`, chunked atomic `deploy-efi <EFI> [--reboot]`, `reboot`, and `poweroff`.

## Quick Start

```powershell
# Host build & unit + header-guideline tests
cmake -B build -S .
cmake --build build --config Release -- /m:4
ctest --test-dir build -C Release --output-on-failure

# Build bootable x86_64 USB image
.\build\Release\cmdeck_mkusb.exe --out build\cmdeck_usb.img --efi build_bare_x86_64\shell\cmdeck_os_esp\EFI\BOOT\BOOTX64.EFI --cmdline "ip=192.168.1.77/24" --drv build_bare_x86_64\drivers\diag.drv --app build_bare_x86_64\apps\hello.app

# Atomic network OTA update (after initial USB boot)
.\build\Release\cmdeck_ctl.exe --host 192.168.1.77 deploy-efi build_bare_x86_64\shell\cmdeck_os_esp\EFI\BOOT\BOOTX64.EFI --reboot
```

## License

BSD Zero Clause License (`0BSD`). See [LICENSE](LICENSE) for details.
