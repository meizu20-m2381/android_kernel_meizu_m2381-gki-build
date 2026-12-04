#!/usr/bin/env bash
# Assemble the M2381 BakaSU LKM init_boot from the stock Flyme ramdisk.
set -euo pipefail

if [ "$#" -ne 4 ]; then
  echo "Usage: $0 <stock-init-boot.img> <built-ksuinit> <built-kernelsu.ko> <output.img>" >&2
  exit 1
fi

STOCK_IMAGE="$1"
KSU_INIT="$2"
KSU_KO="$3"
OUT_IMAGE="$4"
if [ ! -s "$KSU_INIT" ] || [ ! -s "$KSU_KO" ]; then
  echo "ERROR: provide a built ksuinit and kernelsu.ko" >&2
  exit 1
fi
WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT
RAMDISK_DIR="$WORK_DIR/ramdisk"
mkdir -p "$RAMDISK_DIR"

unpack_bootimg --boot_img "$STOCK_IMAGE" --out "$WORK_DIR/unpacked" >/dev/null
(
  cd "$RAMDISK_DIR"
  lz4 -dc "$WORK_DIR/unpacked/ramdisk" | cpio -idmu --quiet
)

PREBUILT_MODULE=$(find "$RAMDISK_DIR" \( -name '*.ko' -o -name '*.ko.*' \) -print -quit)
if [ -n "$PREBUILT_MODULE" ] || [ ! -f "$RAMDISK_DIR/init" ] || [ -e "$RAMDISK_DIR/init.real" ] || [ -e "$RAMDISK_DIR/ksu_config" ]; then
  echo "ERROR: expected an unmodified stock init_boot ramdisk" >&2
  exit 1
fi

mv "$RAMDISK_DIR/init" "$RAMDISK_DIR/init.real"
install -m 0755 "$KSU_INIT" "$RAMDISK_DIR/init"
install -m 0644 "$KSU_KO" "$RAMDISK_DIR/kernelsu.ko"
printf 'bundled=1' > "$RAMDISK_DIR/ksu_config"
chmod 0644 "$RAMDISK_DIR/ksu_config"
(
  cd "$RAMDISK_DIR"
  find . | LC_ALL=C sort | cpio -o -H newc --owner=0:0 --quiet | lz4 -l -9 -c > "$WORK_DIR/ramdisk.lz4"
)
mkbootimg --header_version 4 --os_version 13.0.0 --os_patch_level 2023-10 \
  --ramdisk "$WORK_DIR/ramdisk.lz4" --output "$WORK_DIR/init_boot.img"

if [ "$(wc -c < "$WORK_DIR/init_boot.img")" -gt 8388608 ]; then
  echo "ERROR: init_boot image exceeds the M2381 8 MiB partition" >&2
  exit 1
fi
install -m 0644 "$WORK_DIR/init_boot.img" "$OUT_IMAGE"
