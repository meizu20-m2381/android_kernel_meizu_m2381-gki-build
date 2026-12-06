#!/system/bin/sh
# M2381 AK3 payload dispatcher
kver=$(uname -r)
case "$kver" in
    6.18.*) ;;
    *) exit 0 ;;
esac

reject_payload() {
    log -t m2381-loader "$kver: $1"
    exit 1
}

mode=$(getprop ro.boot.m2381_kernel)
case "$mode" in
    lts|gki) ;;
    "")
        [ "${1:-}" = --cleanup ] && exit 0
        legacy=/data/adb/.m2381-legacy-loader.sh
        [ ! -f "$legacy" ] || exec /system/bin/sh "$legacy"
        exit 0
        ;;
    *) reject_payload "missing or invalid boot kernel type" ;;
esac

payload_id=$(getprop ro.boot.m2381_payload)
case "$payload_id" in
    ""|*[!0-9a-f]*) reject_payload "missing or invalid boot payload ID" ;;
esac
[ "${#payload_id}" -eq 64 ] || reject_payload "invalid boot payload ID length"

payload=/data/adb/m2381_kernel_6.18$mode
cd "$payload" || reject_payload "payload $payload_id is missing"
manifest=$(sha256sum < SHA256SUMS) || reject_payload "cannot hash payload manifest"
[ "${manifest%% *}" = "$payload_id" ] || reject_payload "payload manifest mismatch"
case "$(cat kernel.release 2>/dev/null)" in
    6.18.*) ;;
    *) reject_payload "payload kernel release mismatch" ;;
esac
if [ "${1:-}" = --cleanup ]; then
    [ "$(getprop sys.boot_completed)" = 1 ] || exit 0
    boot_id=$(cat /proc/sys/kernel/random/boot_id) || exit 1
    [ "$(cat .loaded-boot-id 2>/dev/null)" = "$boot_id" ] || exit 0
    # Retain the other current mode, and retire the pre-migration names once.
    rm -rf /data/adb/m2381_lts_payloads \
        /data/adb/m2381_gki61832 /data/adb/m2381_gki61832.* \
        /data/adb/m2381_gki61865 /data/adb/m2381_gki61865.* || exit 1
    rm -f /data/adb/.m2381-legacy-loader.sh \
        /data/adb/boot-completed.d/00-m2381-payload-cleanup.sh
    exit 0
fi
sha256sum -c SHA256SUMS >/dev/null || reject_payload "payload file verification failed"
exec /system/bin/sh "$payload/loader.sh"
