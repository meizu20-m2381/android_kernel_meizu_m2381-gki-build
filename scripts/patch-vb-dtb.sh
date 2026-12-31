#!/usr/bin/env bash
# Apply shared M2381 hardware DTB overrides for both lts and gki modes.
set -euo pipefail

ENABLE_ETE=0
CALIBRATE_CPU_EM=0
dtb_args=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    --enable-ete) ENABLE_ETE=1; shift ;;
    --calibrate-cpu-em) CALIBRATE_CPU_EM=1; shift ;;
    -*) echo "ERROR: unknown option: $1" >&2; exit 1 ;;
    *) dtb_args+=("$1"); shift ;;
  esac
done
[ "${#dtb_args[@]}" -eq 1 ] || { echo "usage: $0 [--enable-ete] [--calibrate-cpu-em] <dtb-path>" >&2; exit 1; }
DTB_PATH="${dtb_args[0]}"
[ -s "$DTB_PATH" ] || { echo "ERROR: missing DTB: $DTB_PATH" >&2; exit 1; }
command -v fdtput >/dev/null 2>&1 || { echo "ERROR: fdtput not found (install device-tree-compiler)" >&2; exit 1; }

# Declare 3 xHCI interrupters on dwc3@a600000 (/bits/ 16 <3> -> [00 03])
# so standalone/dwc3 can allocate secondary interrupter 2 for USB-C audio offload.
fdtput -t bx "$DTB_PATH" /soc/ssusb@a600000/dwc3@a600000 num-hc-interrupters 00 03

# Remove legacy software thermal polling workaround so adc5-gen3 binds adc-tm5-gen3 IRQ driver.
fdtput -d "$DTB_PATH" / meizu,pmic-thermal-polling 2>/dev/null || true

if [ "$CALIBRATE_CPU_EM" = "1" ]; then
  # Calibrate SM8550-AB CPU capacity-dmips-mhz (278/686/1024 normalized) and
  # dynamic-power-coefficient (260/570/1100 uW/MHz/V^2) for LTS WALT builds.
  for node in /cpus/cpu@0 /cpus/cpu@100 /cpus/cpu@200; do
    fdtput -t u "$DTB_PATH" "$node" capacity-dmips-mhz 440
    fdtput -t u "$DTB_PATH" "$node" dynamic-power-coefficient 260
  done
  for node in /cpus/cpu@300 /cpus/cpu@400 /cpus/cpu@500 /cpus/cpu@600; do
    fdtput -t u "$DTB_PATH" "$node" capacity-dmips-mhz 780
    fdtput -t u "$DTB_PATH" "$node" dynamic-power-coefficient 570
  done
  fdtput -t u "$DTB_PATH" /cpus/cpu@700 capacity-dmips-mhz 1024
  fdtput -t u "$DTB_PATH" /cpus/cpu@700 dynamic-power-coefficient 1100
fi

# Strip invalid stock bootargs parameter missing the sysctl. prefix
# (replaced by sysctl.kernel.panic_on_rcu_stall=1 in boot.img cmdline).
command -v fdtget >/dev/null 2>&1 || { echo "ERROR: fdtget not found (install device-tree-compiler)" >&2; exit 1; }
if BOOTARGS=$(fdtget -t s "$DTB_PATH" /chosen bootargs 2>/dev/null); then
  NEW_BOOTARGS=""
  for tok in $BOOTARGS; do
    [ "$tok" = "kernel.panic_on_rcu_stall=1" ] && continue
    NEW_BOOTARGS="${NEW_BOOTARGS:+$NEW_BOOTARGS }$tok"
  done
  if [ "$NEW_BOOTARGS" != "$BOOTARGS" ]; then
    fdtput -t s "$DTB_PATH" /chosen bootargs "$NEW_BOOTARGS"
    VERIFY_BOOTARGS=$(fdtget -t s "$DTB_PATH" /chosen bootargs)
    case " $VERIFY_BOOTARGS " in
      *" kernel.panic_on_rcu_stall=1 "*)
        echo "ERROR: failed to strip kernel.panic_on_rcu_stall=1 from /chosen/bootargs" >&2
        exit 1
        ;;
    esac
  fi
fi

if [ "$ENABLE_ETE" = "1" ]; then
  command -v fdtget >/dev/null 2>&1 || { echo "ERROR: fdtget not found (install device-tree-compiler)" >&2; exit 1; }
  # Enable the CoreSight ETE -> funnel/replicator -> ETR trace path. The stock
  # lts DTB leaves these intermediate nodes disabled; only ETE capture builds
  # (LTS_NO_AUTOFDO) opt in via --enable-ete.
  ETE_NODES=(
    /soc/funnel@13810000
    /soc/funnel@10042000
    /soc/funnel@10045000
    /soc/funnel@10b04000
    /soc/tmc@10b05000
    /soc/replicator@10b06000
    /soc/replicator@10046000
    /soc/replicator@1004e000
  )
  for node in "${ETE_NODES[@]}"; do
    fdtput -t s "$DTB_PATH" "$node" status okay
    status=$(fdtget -t s "$DTB_PATH" "$node" status)
    [ "$status" = "okay" ] || {
      echo "ERROR: failed to enable ETE node $node (status=$status)" >&2
      exit 1
    }
  done
fi
