#!/usr/bin/env bash
# Package a complete "stock Flyme -> 6.18 (ACK LTS or Google Prebuilt GKI) + BakaSU" AnyKernel3 zip.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

MODE="lts"
KERNEL_IMAGE=""
KERNEL_RELEASE=""
INTREE_STAGE=""
OUTTREE_STAGE=""
SIGNED_DIR=""
KSU_KO=""
KSU_INIT=""
FASTMOD_BIN=""
KSUD_BIN=""
AK3_TEMPLATE=""
OUT_ZIP=""
WORK_DIR=""
ENABLE_ETE=false
DEBUG_VARIANT=false

usage() {
  cat <<USAGE
Usage: $0 \
  [--mode lts|gki] \
  --kernel-image <path/to/Image> \
  --kernel-release <release-string> \
  --intree-stage <dir-with-intree-ko> \
  --outtree-stage <dir-with-outtree-ko> \
  [--signed-dir <matching-Google-GKI-system_dlkm-ko-dir> (required for gki mode)] \
  [--ksuinit <newly-built/ksuinit> (required for gki mode)] \
  [--kernelsu-ko <newly-built/kernelsu.ko> (required for gki mode)] \
  --fastmod <path/to/fastmod> \
  --ksud <path/to/ksud> \
  --ak3-template <dir/AnyKernel3> \
  --out-zip <output.zip> \
  [--work-dir <tmp-work-dir>] \
  [--enable-ete] \
  [--debug]
USAGE
  exit 1
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --mode)           MODE="$2"; shift 2 ;;
    --kernel-image)   KERNEL_IMAGE="$2"; shift 2 ;;
    --kernel-release) KERNEL_RELEASE="$2"; shift 2 ;;
    --intree-stage)   INTREE_STAGE="$2"; shift 2 ;;
    --outtree-stage)  OUTTREE_STAGE="$2"; shift 2 ;;
    --signed-dir)     SIGNED_DIR="$2"; shift 2 ;;
    --ksuinit)        KSU_INIT="$2"; shift 2 ;;
    --kernelsu-ko)    KSU_KO="$2"; shift 2 ;;
    --fastmod)        FASTMOD_BIN="$2"; shift 2 ;;
    --ksud)           KSUD_BIN="$2"; shift 2 ;;
    --ak3-template)   AK3_TEMPLATE="$2"; shift 2 ;;
    --out-zip)        OUT_ZIP="$2"; shift 2 ;;
    --work-dir)       WORK_DIR="$2"; shift 2 ;;
    --enable-ete)     ENABLE_ETE=true; shift ;;
    --debug)          DEBUG_VARIANT=true; shift ;;
    *) echo "Unknown arg: $1" >&2; usage ;;
  esac
done

for v in KERNEL_IMAGE KERNEL_RELEASE INTREE_STAGE OUTTREE_STAGE FASTMOD_BIN KSUD_BIN AK3_TEMPLATE OUT_ZIP; do
  if [ -z "${!v}" ]; then
    echo "Missing required argument for $v" >&2
    usage
  fi
done

if [ ! -f "$KSUD_BIN" ] || [ ! -s "$KSUD_BIN" ]; then
  echo "ERROR: --ksud must point to a nonempty file" >&2
  exit 1
fi

case "$MODE" in
  lts)
    [ -z "$SIGNED_DIR" ] || { echo "ERROR: --signed-dir requires GKI mode" >&2; exit 1; }
    ;;
  gki)
    if [ ! -d "$SIGNED_DIR" ]; then
      echo "ERROR: gki mode requires --signed-dir for the selected Google GKI build" >&2
      exit 1
    fi
    if [ ! -s "$KSU_INIT" ] || [ ! -s "$KSU_KO" ]; then
      echo "ERROR: gki mode requires --ksuinit and --kernelsu-ko from the current build" >&2
      exit 1
    fi
    ;;
  *) echo "Unknown mode: $MODE" >&2; usage ;;
esac

if [ "$ENABLE_ETE" = "true" ] && [ "$MODE" != "lts" ]; then
  echo "ERROR: --enable-ete is only supported in lts mode" >&2
  exit 1
fi

if [ "$DEBUG_VARIANT" = "true" ] && [ "$MODE" != "lts" ]; then
  echo "ERROR: --debug is only supported in lts mode" >&2
  exit 1
fi

if [ -z "$WORK_DIR" ]; then
  WORK_DIR="$(mktemp -d /tmp/m2381-ak3.XXXXXX)"
  trap 'rm -rf "$WORK_DIR"' EXIT
else
  rm -rf "$WORK_DIR"
  mkdir -p "$WORK_DIR"
fi

echo "==> [1/5] Indexing freshly built .ko modules (mode=$MODE)"
declare -A MODULE_PATH=() MODULE_SOURCE=()

index_modules() {
  local dir="$1" source="$2" file name
  shift 2
  [ -d "$dir" ] || return 0
  find "$dir" "$@" -type f -name '*.ko' -print0 > "$WORK_DIR/module-paths"
  while IFS= read -r -d '' file; do
    name=${file##*/}
    if [[ -n "${MODULE_PATH[$name]+set}" ]]; then
      case "$MODE:${MODULE_SOURCE[$name]}:$source:$name" in
        lts:intree:outtree:hci_uart.ko|lts:intree:outtree:btsdio.ko|lts:intree:outtree:btbcm.ko|\
        lts:intree:outtree:btqca.ko|lts:intree:outtree:coresight.ko|lts:intree:outtree:bluetooth.ko|\
        lts:intree:outtree:rfcomm.ko|lts:intree:outtree:hidp.ko|lts:intree:outtree:rfkill.ko)
          echo "    $name: selecting out-of-tree module over in-tree copy"
          ;;
        *)
          printf 'ERROR: multiple providers for %s: %s and %s\n' "$name" "${MODULE_PATH[$name]}" "$file" >&2
          return 1
          ;;
      esac
    fi
    MODULE_PATH[$name]="$file"
    MODULE_SOURCE[$name]="$source"
  done < "$WORK_DIR/module-paths"
}

index_modules "$INTREE_STAGE" intree
index_modules "$OUTTREE_STAGE" outtree
index_modules "$SIGNED_DIR" signed -maxdepth 1
rm -f "$WORK_DIR/module-paths"
echo "    indexed .ko count: ${#MODULE_PATH[@]}"

# Built-in (=y in m2381_lts.config) modules only skipped in lts mode
SKIP_LTS_BUILTIN="cmd-db.ko qcom_rpmh.ko bwmon.ko dcvs_fp.ko memlat.ko msm_lmh_dcvs.ko msm_performance.ko qcom-cpufreq-hw.ko qcom-dcvs.ko qcom-pmu-lib.ko qcom_llcc_pmu.ko qcom_lpm.ko sched-walt.ko thermal_pause.ko zram.ko zsmalloc.ko qcom-scm.ko qcom_scm.ko arm_smmu.ko sync_fence.ko tmecom-intf.ko tmecom_intf.ko qcom_ice.ko i2c-qcom-geni.ko spi-geni-qcom.ko"
# Superseded module names in old manifests
SKIP_SUPERSEDED="qcom-rpmh-regulator.ko qcom-spmi-adc5.ko qcom_eud.ko qcom_glink_rpm.ko"

is_skipped_mod() {
  local name="$1"
  case " $SKIP_SUPERSEDED " in
    *" $name "*) return 0 ;;
  esac
  if [ "$MODE" = "lts" ]; then
    case " $SKIP_LTS_BUILTIN " in
      *" $name "*) return 0 ;;
    esac
  fi
  return 1
}

stage_ko_and_filter_list() {
  local target_dir="$1"
  local src_list="$2"
  local dst_list="$3"
  local placed=0
  local skipped=0
  local missing=0
  : > "$dst_list"
  while IFS= read -r line || [ -n "$line" ]; do
    local s="${line%%#*}"
    s="$(echo "$s" | tr -d '[:space:]')"
    [ -n "$s" ] || continue
    local bname="${s##*/}"
    if [[ -n "${MODULE_PATH[$bname]+set}" ]]; then
      cp -f -- "${MODULE_PATH[$bname]}" "$target_dir/$bname"
      echo "$s" >> "$dst_list"
      placed=$((placed + 1))
    elif is_skipped_mod "$bname"; then
      skipped=$((skipped + 1))
    else
      echo "ERROR: missing freshly built module: $bname (required by $src_list)" >&2
      missing=$((missing + 1))
    fi
  done < "$src_list"
  [ "$missing" -eq 0 ] || exit 1
  echo "$placed (skipped: $skipped)"
}

echo "==> [2/5] Building runtime /data/adb payload"
PL_DIR="$WORK_DIR/payload-stage"
mkdir -p "$PL_DIR"
PL_RES=$(stage_ko_and_filter_list "$PL_DIR" "$REPO_ROOT/configs/modules.load" "$PL_DIR/modules.load")
echo "    runtime payload modules staged: $PL_RES"
# ETE trace capture builds ship CoreSight link/source modules in the runtime
# payload directory for on-demand insmod. They are intentionally left out of
# modules.load so normal boot does not load them.
if [ "$ENABLE_ETE" = "true" ]; then
  for bname in coresight-funnel.ko coresight-replicator.ko coresight-etm4x.ko; do
    if [[ -z "${MODULE_PATH[$bname]+set}" ]]; then
      echo "ERROR: missing freshly built ETE module: $bname" >&2
      exit 1
    fi
    [ ! -e "$PL_DIR/$bname" ] ||
      { echo "ERROR: ETE module $bname already staged via modules.load" >&2; exit 1; }
    cp -f -- "${MODULE_PATH[$bname]}" "$PL_DIR/$bname"
    echo "    ETE module staged for on-demand insmod: $bname"
  done
  if [[ -n "${MODULE_PATH[coresight-trbe.ko]+set}" ]]; then
    [ ! -e "$PL_DIR/coresight-trbe.ko" ] ||
      { echo "ERROR: ETE module coresight-trbe.ko already staged via modules.load" >&2; exit 1; }
    cp -f -- "${MODULE_PATH[coresight-trbe.ko]}" "$PL_DIR/coresight-trbe.ko"
    echo "    ETE module staged for on-demand insmod: coresight-trbe.ko"
  else
    echo "    coresight-trbe.ko not built; skipping optional TRBE module"
  fi
fi
# Optional on-demand diagnostic modules in LTS builds: staged into the runtime
# payload directory for manual insmod, intentionally omitted from modules.load.
if [ "$MODE" = "lts" ]; then
  for bname in m2381_perf_watch.ko m2381_burst_cap.ko; do
    if [[ -n "${MODULE_PATH[$bname]+set}" ]]; then
      [ ! -e "$PL_DIR/$bname" ] ||
        { echo "ERROR: optional module $bname already staged via modules.load" >&2; exit 1; }
      cp -f -- "${MODULE_PATH[$bname]}" "$PL_DIR/$bname"
      echo "    optional module staged for manual insmod: $bname"
    fi
  done
fi
install -m 0755 "$REPO_ROOT/runtime/loader.sh" "$PL_DIR/loader.sh"
install -m 0755 "$FASTMOD_BIN" "$PL_DIR/fastmod"
(
  cd "$PL_DIR"
  printf '%s\n' "$KERNEL_RELEASE" > kernel.release
  sha256sum kernel.release modules.load loader.sh fastmod *.ko > SHA256SUMS
)
PAYLOAD_ID=$(sha256sum < "$PL_DIR/SHA256SUMS")
PAYLOAD_ID=${PAYLOAD_ID%% *}

echo "==> [3/5] Building boot.img (header v4, cmdline embedded)"
BOOT_CMDLINE="loglevel=7 audit_backlog_limit=2000 log_buf_len=2M firmware_class.path=/vendor/firmware,/vendor/firmware_mnt/image sysctl.kernel.firmware_config.force_sysfs_fallback=1 deferred_probe_timeout=24 mitigations=off qcom_scm.download_mode=mini sched_proxy_exec=0 rcutree.enable_rcu_lazy=1"
if [ "$MODE" = "lts" ]; then
  BOOT_CMDLINE="$BOOT_CMDLINE printk.console_no_auto_verbose=0 sysctl.kernel.watchdog_thresh=5 sysctl.kernel.hardlockup_panic=1 sysctl.kernel.softlockup_panic=1 sysctl.kernel.hung_task_timeout_secs=30 sysctl.kernel.panic_on_rcu_stall=1 panic_sys_info=all_bt,blocked_tasks"
fi
BOOT_CMDLINE="$BOOT_CMDLINE androidboot.m2381_kernel=$MODE androidboot.m2381_payload=$PAYLOAD_ID"
AK_DIR="$WORK_DIR/ak3"
mkdir -p "$AK_DIR/images" "$AK_DIR/payload"
mkbootimg \
  --header_version 4 \
  --os_version 13.0.0 \
  --os_patch_level 2023-10 \
  --kernel "$KERNEL_IMAGE" \
  --cmdline "$BOOT_CMDLINE" \
  --output "$AK_DIR/images/boot.img"

echo "==> [4/5] Building vendor_boot.img (lz4 -l -9 legacy ramdisk)"
VB_DIR="$WORK_DIR/vb"
mkdir -p "$VB_DIR"
tar -C "$VB_DIR" -xJf "$REPO_ROOT/prebuilt/vendor_boot-base.tar.xz"
PREBUILT_MODULE=$(find "$VB_DIR/rd" \( -name '*.ko' -o -name '*.ko.*' \) -print -quit)
if [ -n "$PREBUILT_MODULE" ]; then
  echo "ERROR: vendor_boot template contains a prebuilt module: $PREBUILT_MODULE" >&2
  exit 1
fi
cp -f "$VB_DIR/rd/lib/modules/modules.load" "$VB_DIR/modules.load.orig"
VB_RES=$(stage_ko_and_filter_list "$VB_DIR/rd/lib/modules" "$VB_DIR/modules.load.orig" "$VB_DIR/rd/lib/modules/modules.load")
cp -f "$VB_DIR/rd/lib/modules/modules.load" "$VB_DIR/rd/lib/modules/modules.load.recovery"
rm -f "$VB_DIR/modules.load.orig"
echo "    vendor_boot first-stage modules staged: $VB_RES"
# Android's first-stage modprobe reads the indexes from this ramdisk.
# Generate them from the staged modules so removed or replaced modules cannot
# leave obsolete dependencies in the copied template.
INDEX_ROOT="$WORK_DIR/module-index"
INDEX_DIR="$INDEX_ROOT/lib/modules/$KERNEL_RELEASE"
mkdir -p "$INDEX_DIR"
cp "$VB_DIR/rd/lib/modules/"*.ko "$INDEX_DIR/"
touch "$INDEX_DIR/modules.order" "$INDEX_DIR/modules.builtin" "$INDEX_DIR/modules.builtin.modinfo"
depmod -b "$INDEX_ROOT" "$KERNEL_RELEASE"
sed -E 's@([^[:space:]]+\.ko)@/lib/modules/\1@g' "$INDEX_DIR/modules.dep" > "$VB_DIR/rd/lib/modules/modules.dep"
cp "$INDEX_DIR"/modules.{alias,softdep} "$VB_DIR/rd/lib/modules/"

(
  cd "$VB_DIR/rd"
  find . | LC_ALL=C sort | cpio -o -H newc --quiet | lz4 -l -9 -c > "$VB_DIR/vendor_ramdisk00"
)
VENDOR_CMDLINE="video=vfb:640x400,bpp=32,memsize=3072000 qcom_geni_serial.con_enabled=0 page_poison=1 sysrq_always_enabled bootconfig buildvariant=user printk.devkmsg=on androidboot.init_rc=/metadata/m2381-gki61832/init.m2381-gki.rc android_arch_task_struct_size=512"
if [ "$MODE" != "lts" ]; then
  VENDOR_CMDLINE="$VENDOR_CMDLINE nosoftlockup"
fi
if [ "$MODE" = "lts" ]; then
  VB_DTB_SRC="$REPO_ROOT/prebuilt/dtb-lts.dtb"
  [ -s "$VB_DTB_SRC" ] || { echo "ERROR: missing LTS DTB: $VB_DTB_SRC" >&2; exit 1; }
else
  VB_DTB_SRC="$VB_DIR/dtb"
fi
VB_DTB="$VB_DIR/vendor_boot.dtb"
cp -f "$VB_DTB_SRC" "$VB_DTB"
DTB_PATCH_ARGS=()
DTB_PATCH_NOTE=""
if [ "$MODE" = "lts" ]; then
  DTB_PATCH_ARGS+=(--calibrate-cpu-em)
  DTB_PATCH_NOTE="${DTB_PATCH_NOTE}, CPU EM calibrated"
fi
if [ "$ENABLE_ETE" = "true" ]; then
  DTB_PATCH_ARGS+=(--enable-ete)
  DTB_PATCH_NOTE="${DTB_PATCH_NOTE}, ETE routing enabled"
fi
bash "$SCRIPT_DIR/patch-vb-dtb.sh" "${DTB_PATCH_ARGS[@]}" "$VB_DTB"
echo "    vendor_boot DTB ($MODE): $VB_DTB_SRC (patched -> $VB_DTB$DTB_PATCH_NOTE)"
mkbootimg \
  --header_version 4 \
  --pagesize 0x00001000 \
  --kernel_offset 0x00008000 \
  --ramdisk_offset 0x01000000 \
  --tags_offset 0x00000100 \
  --dtb_offset 0x01f00000 \
  --dtb "$VB_DTB" \
  --vendor_bootconfig "$VB_DIR/bootconfig" \
  --vendor_cmdline "$VENDOR_CMDLINE" \
  --ramdisk_type 1 \
  --ramdisk_name "" \
  --vendor_ramdisk_fragment "$VB_DIR/vendor_ramdisk00" \
  --vendor_boot "$AK_DIR/images/vendor_boot.img"

echo "==> [5/5] Assembling AnyKernel3 zip: $OUT_ZIP"
# The M2381 installer writes complete images and only uses the AK3 bootstrap.
install -m 0644 "$AK3_TEMPLATE/LICENSE" "$AK_DIR/LICENSE"
AK_META=META-INF/com/google/android
install -Dm755 "$AK3_TEMPLATE/$AK_META/update-binary" "$AK_DIR/$AK_META/update-binary"
install -Dm644 "$AK3_TEMPLATE/$AK_META/updater-script" "$AK_DIR/$AK_META/updater-script"
install -Dm755 "$AK3_TEMPLATE/tools/busybox" "$AK_DIR/tools/busybox"
install -m 0755 "$AK3_TEMPLATE/tools/ak3-core.sh" "$AK_DIR/tools/ak3-core.sh"

install -m 0644 "$REPO_ROOT/prebuilt/dtbo.img" "$AK_DIR/images/dtbo.img"

if [ "$MODE" = "gki" ]; then
  bash "$SCRIPT_DIR/pack-init-boot.sh" "$REPO_ROOT/prebuilt/init_boot-stock.img" \
    "$KSU_INIT" "$KSU_KO" "$AK_DIR/images/init_boot.img"
  KERNEL_NAME="Google GKI + BakaSU LKM"
else
  install -m 0644 "$REPO_ROOT/prebuilt/init_boot-stock.img" "$AK_DIR/images/init_boot.img"
  KERNEL_NAME="ACK LTS + built-in BakaSU"
fi

(
  cd "$PL_DIR"
  tar --owner=0 --group=0 --numeric-owner -cf "$AK_DIR/payload/data-modules.tar" ./*
)
install -m 0755 "$KSUD_BIN" "$AK_DIR/payload/ksud"
install -m 0755 "$REPO_ROOT/runtime/m2381-618-loader.sh" "$AK_DIR/payload/m2381-618-loader.sh"
install -m 0755 "$REPO_ROOT/runtime/m2381-payload-cleanup.sh" "$AK_DIR/payload/m2381-payload-cleanup.sh"
if [ "$DEBUG_VARIANT" = "true" ]; then
  sed "s/echo 4 > \/proc\/sys\/kernel\/printk/echo 7 > \/proc\/sys\/kernel\/printk/" \
    "$REPO_ROOT/runtime/m2381-loglevel.sh" > "$AK_DIR/payload/m2381-loglevel.sh"
  chmod 0755 "$AK_DIR/payload/m2381-loglevel.sh"
  grep -Fq "echo 7 > /proc/sys/kernel/printk" "$AK_DIR/payload/m2381-loglevel.sh"
  sh -n "$AK_DIR/payload/m2381-loglevel.sh"
else
  install -m 0755 "$REPO_ROOT/runtime/m2381-loglevel.sh" "$AK_DIR/payload/m2381-loglevel.sh"
fi
install -m 0644 "$REPO_ROOT/ak3/init.m2381-gki.rc" "$AK_DIR/payload/init.m2381-gki.rc"

sed -e "s/@RELEASE@/$KERNEL_RELEASE/g" -e "s/@PAYLOAD_ID@/$PAYLOAD_ID/g" \
    -e "s/@MODE@/$MODE/g" -e "s/@KERNEL_NAME@/$KERNEL_NAME/g" "$REPO_ROOT/ak3/anykernel.sh" > "$AK_DIR/anykernel.sh"
chmod 0755 "$AK_DIR/anykernel.sh"
sh -n "$AK_DIR/anykernel.sh"

mkdir -p "$(dirname "$OUT_ZIP")"
rm -f "$OUT_ZIP"
(
  cd "$AK_DIR"
  zip -r9 -q "$OUT_ZIP" .
)

ls -lh "$OUT_ZIP"
sha256sum "$OUT_ZIP"
