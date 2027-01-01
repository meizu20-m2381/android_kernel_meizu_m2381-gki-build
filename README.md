# android_kernel_meizu_m2381-gki-build

AnyKernel3 build, packaging, and parallel runtime module loader for **Meizu 20 (M2381 / SM8550)**. GitHub Actions builds separate **ACK 6.18 LTS** and **official Google GKI** AnyKernel3 packages. The LTS kernel and all its modules are built from source; userspace tools are built with Android NDK r30.

## Repository Layout

- `build.py`: Builds [`android_kernel_meizu_m2381-modules`](https://github.com/meizu20-m2381/android_kernel_meizu_m2381-modules) against ACK 6.18, and fetches official Google GKI images, metadata, and signed modules via `fetch-gki`.
- `gki-drivers/`: Pinned Qualcomm/Meizu device drivers, WALT, and private headers for official Google GKI builds.
- `standalone/`: Out-of-tree bridge modules (`dwc3`, `ufs`, `geni`, `drm_dp`, `soc_usb`, `ice`, `tmecom`, `panel_regulator`, `eusb2`, `host`).
- `fastmod/`: Native ARM64 8-thread DAG `finit_module()` loader.
- `runtime/`: Init-driven boot-time module loader and post-boot scripts (`init.m2381-gki.rc`, `m2381-618-loader.sh`, `m2381-payload-cleanup.sh`, `m2381-loglevel.sh`, `loader.sh`).
- `scripts/`: Packaging, DTB patching, and ABI/payload verification scripts (`pack-ak3.sh`, `pack-init-boot.sh`, `patch-vb-dtb.sh`, `check-cfg80211-abi.sh`).
- `configs/modules.load`: Ordered runtime module list (up to 219 entries; LTS builds automatically omit drivers built into the kernel).

## Building

### GitHub Actions

Run the **ACK 6.18 LTS AK3 Package** or **Google GKI AK3 Package** workflow in GitHub Actions:

- **ACK 6.18 LTS**: Builds the kernel, in-tree/out-of-tree modules, and AnyKernel3 package from source (`boot`, `vendor_boot`, `dtbo`, stock `init_boot`, and runtime payload).
- **Official Google GKI**: Targets Android 17 6.18 KMI 6 (default Google build `17326263`). Copies the official `Image` and 16 signed modules byte for byte, builds BakaSU LKM (`init_boot`) and device modules from source against that build's ACK revision and toolchain, and keeps stock DTB properties.

Both workflows verify `kiwi`/`cfg80211` structure layouts, module dependencies, symbol CRCs, and ZIP payload integrity before upload.

### Local Build & Packaging

Build out-of-tree modules against a local ACK 6.18 output directory:

```sh
python3 build.py build-modules \
  --kernel-src /path/to/ack-6.18 \
  --kernel-out /path/to/out \
  --modules-src /path/to/android_kernel_meizu_m2381-modules \
  --extra-symvers /path/to/intree-Module.symvers \
  --stage /path/to/stage \
  --clang-bin /path/to/clang/bin
```

Package an AnyKernel3 ZIP with `scripts/pack-ak3.sh --mode lts` or `--mode gki` (GKI mode additionally passes `--signed-dir`, `--ksuinit`, and `--kernelsu-ko` so `scripts/pack-init-boot.sh` assembles the patched `init_boot`).

## Installation & Boot Flow

Install either AK3 ZIP from a fully booted, rooted Android system with `/data` checkpointing enabled. The installer verifies the incoming payload, backs up existing partitions and `/data/adb/ksud`, writes the images, and updates the mode-specific payload directory (`/data/adb/m2381_kernel_6.18lts` for LTS, `/data/adb/m2381_kernel_6.18gki` for Google GKI) along with `/data/adb/ksud` so userspace stays aligned with the kernel's BakaSU UAPI.

Boot sequence:

1. **First-stage init** loads first-stage modules from `vendor_boot`. `boot.img` passes `ro.boot.m2381_kernel` and `ro.boot.m2381_payload` on the kernel command line. In Google GKI mode, `init_boot` loads `kernelsu.ko` so the `u:r:ksu:s0` SELinux domain is available before second-stage init starts the runtime loader (in LTS mode, BakaSU is built into `boot.img`).
2. **Second-stage init** imports `/metadata/m2381-gki61832/init.m2381-gki.rc` and runs `m2381.runtime_loader` (`/data/adb/m2381-618-loader.sh`) synchronously in `on load-bpf-programs` (after `post-fs-data` / `installkey /data` and before `zygote-start`).
3. **Runtime loader** selects the matching payload directory, verifies the payload ID, kernel release, and file hashes, then invokes `loader.sh` and `fastmod` to load runtime modules in parallel (guarded against re-entry by `.loaded-boot-id`).

Check `/data/adb/m2381-loader-last.log`, `load.log` in the active payload directory, or `dmesg | grep -E 'm2381-(gki|loader)'` for boot diagnostics. To roll back, reinstall the matching complete AK3 ZIP or restore the matching partition backups, payload directory, and `/data/adb/ksud` together.

## Upstream Sources

- Qualcomm/Meizu 6.18 bridge drivers (`standalone/`): https://github.com/baizhi958216/android_kernel_meizu_m2391
- GKI device drivers & WALT (`gki-drivers/`): pinned baseline from `android_kernel_meizu_m2381-ack-6.18-lts` (`b374bce72`)
- Out-of-tree modules: https://github.com/meizu20-m2381/android_kernel_meizu_m2381-modules
- ACK 6.18-lts kernel: https://github.com/meizu20-m2381/android_kernel_meizu_m2381-ack-6.18-lts
