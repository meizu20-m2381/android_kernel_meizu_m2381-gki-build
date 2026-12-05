# android_kernel_meizu_m2381-gki-build

Build orchestration and fast parallel module loader for **Meizu 20 (M2381 / SM8550)**. GitHub Actions builds separate **ACK 6.18 LTS** and **official Google GKI** AnyKernel3 packages. The LTS kernel and all its modules are built from source. Userspace tools are built with **Android NDK r29**.

## Repository Layout

- `build.py`: Builds [`android_kernel_meizu_m2381-modules`](https://github.com/meizu20-m2381/android_kernel_meizu_m2381-modules) against ACK 6.18. The `fetch-gki` subcommand downloads the official GKI Image, build metadata, and signed modules from the same build.
- `standalone/`: Source for out-of-tree bridge modules (`walt`, `dwc3`, `ufs`, `geni`, `drm_dp`, `soc_usb`, `ice`, `tmecom`, `panel_regulator`, `eusb2`, `host`).
- `fastmod/`: Native ARM64 8-thread DAG `finit_module()` loader (~710 ms for 219 modules vs ~3.8 s serial `insmod`).
- `runtime/`: Boot-time module loader scripts (`00-m2381-618-loader.sh`, `loader.sh`).
- `configs/modules.load`: Ordered list of 219 runtime modules.

## Quick Start

Run the **ACK 6.18 LTS AK3 Package** or **Google GKI AK3 Package** workflow in GitHub Actions. To build out-of-tree modules against a local ACK 6.18 build directory, run:

   ```sh
   python3 build.py build-modules \
     --kernel-src /path/to/ack-6.18 \
     --kernel-out /path/to/out-gki \
     --modules-src /path/to/android_kernel_meizu_m2381-modules \
     --extra-symvers /path/to/intree-Module.symvers \
     --stage /path/to/stage \
     --clang-bin /path/to/clang/bin
   ```

## Official Google GKI images

The Google GKI workflow targets Android 17 6.18 KMI 6 and defaults to Google build `17093686` (ACK `17b650a4e41b`, Linux 6.18.39). The official Image and its 16 signed modules are copied byte for byte. BakaSU and the device modules are built from source with the official ACK revision, configuration, and toolchain recorded for that Image. The build takes Meizu device sources from the LTS repository and links against the Google and device exports included in the ZIP. Both workflows compare the Kiwi and cfg80211 structure layouts and check packaged dependencies, symbol CRCs, and ZIP payload integrity before upload.

Full AK3 packages require a nonempty UAPI 6 fallback binary via `--ksud`.

For manual LKM packaging, `scripts/pack-ak3.sh --mode gki` takes `--signed-dir` from the selected Google GKI build and `--ksuinit` and `--kernelsu-ko` from the current BakaSU build. `scripts/pack-init-boot.sh` uses those inputs with `prebuilt/init_boot-stock.img` to assemble the patched v4 image during packaging.

Install either AK3 ZIP from a fully booted, rooted Android system with `/data` checkpointing enabled. LTS uses `/data/adb/m2381_kernel_6.18lts` and Google GKI uses `/data/adb/m2381_kernel_6.18gki`. The installer verifies the incoming payload and replaces the directory for that mode after writing the images. After the new kernel boots and loads its runtime modules successfully, the boot-completed hook removes the retired `m2381_lts_payloads`, `m2381_gki61832` and `m2381_gki61865` payloads and their legacy copies. The other mode's new directory is retained.

The boot image sets `ro.boot.m2381_kernel` and `ro.boot.m2381_payload`. The post-fs-data hook uses the type to select the directory, then checks the manifest ID, full kernel release, and file hashes before loading modules. Check `load.log` in that directory. Rejections appear under the `m2381-loader` logcat tag. To roll back to a different payload, reinstall its complete matching ZIP or restore its matching runtime payload and hook along with the partition backups.

## Upstream Sources

- Qualcomm/Meizu 6.18 bridge drivers (`standalone/{dwc3,ufs,geni,drm_dp,soc_usb,ice,tmecom,panel_regulator,eusb2,host}`): https://github.com/baizhi958216/android_kernel_meizu_m2391
- WALT scheduler (`standalone/walt`): https://git.codelinaro.org/clo/la/kernel/qcom (`kernel.lnx.6.12.r70-rel`)
- Out-of-tree modules: https://github.com/meizu20-m2381/android_kernel_meizu_m2381-modules
- ACK 6.18-lts kernel: https://github.com/meizu20-m2381/android_kernel_meizu_m2381-ack-6.18-lts
