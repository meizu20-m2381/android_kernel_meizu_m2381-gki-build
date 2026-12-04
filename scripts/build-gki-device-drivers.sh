#!/usr/bin/env bash
set -euo pipefail

src=$(realpath "$1")
donor=$(realpath "$2")
out=$(realpath "$3")
prebuilt=$(realpath "$4")
stage=$(realpath -m "$5")
release=$(sed -n 's/^kernel_release=//p' "$prebuilt/gki-info.txt")
test -n "$release"

# Build device-specific sources against the same ACK headers as Google GKI.
# The donor supplies device code and its private interfaces.
drivers="$out/device-driver-sources"
walt="$src/kernel/sched/walt"
mkdir -p "$drivers"/{soc,dcvs,idle,performance,thermal,include} "$walt"
cp -a "$donor/kernel/sched/walt/." "$walt/"
sed -i 's/^static bool walt_enable = true;/static bool walt_enable;/' "$walt/walt.c"
grep -Fxq 'static bool walt_enable;' "$walt/walt.c"
sed -i 's|#define TRACE_INCLUDE_PATH /root/meizu20/.*|#define TRACE_INCLUDE_PATH ../../kernel/sched/walt|' \
    "$walt/trace.h" "$walt/perf_trace_counters.h"

cp "$donor"/drivers/soc/qcom/{cmd-db.c,rpmh.c,rpmh-rsc.c,rpmh-internal.h,trace-rpmh.h,msm_performance.c} "$drivers/soc/"
cp "$donor"/drivers/soc/qcom/dcvs/*.{c,h} "$drivers/dcvs/"
cp "$donor"/drivers/cpuidle/governors/{qcom-lpm*,qcom-cluster-lpm.c,trace-*lpm.h} "$drivers/idle/"
sed -i '\|^#include <trace/hooks/pm_domain\.h>$|d' "$drivers/idle/qcom-cluster-lpm.c"
cp "$donor"/drivers/{perf/qcom_llcc_pmu.c,cpufreq/qcom-cpufreq-hw.c} "$drivers/performance/"
cp "$donor"/drivers/thermal/qcom/{msm_lmh_dcvs,thermal_pause}.c "$drivers/thermal/"

bridge=https://raw.githubusercontent.com/baizhi958216/android_kernel_meizu_m2391/d3fdffbf59f5b1116307123362abed59e083ec74/drivers/thermal/qcom
for module in cpu_voltage_cooling qti_cpufreq_cdev; do
    curl -fsSL --retry 3 "$bridge/$module.c" -o "$drivers/thermal/$module.c"
done

printf '%s\n' 'obj-m += soc/ dcvs/ idle/ performance/ thermal/' >"$drivers/Kbuild"
printf '%s\n' 'obj-m += cmd-db.o qcom_rpmh.o msm_performance.o' \
    'qcom_rpmh-y := rpmh-rsc.o rpmh.o' 'ccflags-y += -I$(src)' >"$drivers/soc/Kbuild"
sed -E 's/obj-\$\(CONFIG_[A-Z0-9_]*\)/obj-m/g' "$donor/drivers/soc/qcom/dcvs/Makefile" >"$drivers/dcvs/Kbuild"
printf '%s\n' 'obj-m += qcom_lpm.o' \
    'qcom_lpm-y := qcom-lpm.o qcom-cluster-lpm.o qcom-lpm-sysfs.o' 'ccflags-y += -I$(src)' >"$drivers/idle/Kbuild"
printf '%s\n' 'obj-m += qcom-cpufreq-hw.o qcom_llcc_pmu.o' >"$drivers/performance/Kbuild"
printf '%s\n' 'obj-m += cpu_voltage_cooling.o qti_cpufreq_cdev.o msm_lmh_dcvs.o thermal_pause.o' >"$drivers/thermal/Kbuild"

# Stage private device interfaces and the RPMh headers shared by the rebuilt
# RPMh and DCVS modules. The compiler uses Google's core kernel headers.
for header in dt-bindings/soc/qcom,rpmh-rsc.h \
    linux/sched/walt.h linux/scmi_memlat.h linux/scmi_plh.h linux/scmi_pmu.h linux/thermal_pause.h \
    soc/qcom/dcvs.h soc/qcom/msm_performance.h soc/qcom/of_common.h soc/qcom/pmu_lib.h \
    soc/qcom/qcom_llcc_pmu.h soc/qcom/rpmh.h; do
    install -D "$donor/include/$header" "$drivers/include/$header"
done

kbuild=(make -C "$src" O="$out" ARCH=arm64 LLVM=1 LLVM_IAS=1
    CROSS_COMPILE=aarch64-linux-gnu- HOSTCC=gcc "KERNELRELEASE=$release" -j"$(nproc)")
"$src/scripts/config" --file "$out/.config" -m CFG80211 -d MODULE_SIG_ALL
"${kbuild[@]}" olddefconfig
grep -Fxq 'CONFIG_CFG80211=m' "$out/.config"
"${kbuild[@]}" modules_prepare

awk -F '\t' '!seen[$2]++' "$prebuilt/vmlinux.symvers" "$prebuilt/gki-sysdlkm.symvers" >"$out/Module.symvers"
"${kbuild[@]}" M="$walt" MO="$out/device-walt" CONFIG_SCHED_WALT=m CONFIG_SCHED_WALT_NR_CPUS=8 \
    "KCFLAGS=-I$drivers/include -DCONFIG_SCHED_WALT_MODULE=1 -DCONFIG_SCHED_WALT_NR_CPUS=8" modules

flags=""
for option in QCOM_COMMAND_DB QCOM_RPMH QCOM_DCVS QCOM_DCVS_FP QCOM_MEMLAT QCOM_PMU_LIB \
    QCOM_LLCC_PMU QCOM_BWMON MSM_PERFORMANCE QTI_THERMAL_LIMITS_DCVS ARM_QCOM_CPUFREQ_HW \
    CPU_IDLE_GOV_QCOM_LPM SCHED_WALT QTI_CPU_PAUSE_COOLING_DEVICE; do
    flags+=" -DCONFIG_${option}_MODULE=1"
done
"${kbuild[@]}" M="$drivers" MO="$out/device-drivers" \
    "NOSTDINC_FLAGS=-nostdinc -I$drivers/include" "KCFLAGS=$flags" \
    "KBUILD_EXTRA_SYMBOLS=$out/device-walt/Module.symvers" modules
"${kbuild[@]}" M="$src/net/wireless" MO="$out/device-cfg80211" modules

awk -F '\t' '!seen[$2]++' "$out/Module.symvers" "$out/device-walt/Module.symvers" \
    "$out/device-drivers/Module.symvers" "$out/device-cfg80211/Module.symvers" >"$out/Module.symvers.new"
mv "$out/Module.symvers.new" "$out/Module.symvers"
cp "$prebuilt"/{modules.builtin,modules.builtin.modinfo} "$out/"

mkdir -p "$stage/lib/modules/$release"
find "$out"/device-{walt,drivers,cfg80211} -type f -name '*.ko' \
    -exec cp -f -- {} "$stage/lib/modules/$release/" \;
llvm-strip --strip-debug "$stage/lib/modules/$release/"*.ko
