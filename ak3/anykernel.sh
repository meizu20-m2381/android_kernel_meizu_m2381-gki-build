### AnyKernel3 Multi-Partition Install Script for Meizu 20 (M2381)

properties() { '
kernel.string=Meizu 20 @RELEASE@ (@KERNEL_NAME@)
do.devicecheck=1
do.modules=0
do.systemless=1
do.cleanup=1
do.cleanuponabort=0
device.name1=meizu20
device.name2=m2381
device.name3=
device.name4=
device.name5=
supported.versions=
supported.patchlevels=
supported.vendorpatchlevels=
'; } # end properties

### AnyKernel install
BLOCK=/dev/block/by-name/boot;
IS_SLOT_DEVICE=1;
RAMDISK_COMPRESSION=auto;
PATCH_VBMETA_FLAG=auto;

. tools/ak3-core.sh;

# ak3-core resolves $BLOCK with the slot behind a local scope; resolve the suffix here
# so every partition path below is explicit.
if [ -z "$SLOT" ]; then
  SLOT=$(getprop ro.boot.slot_suffix 2>/dev/null);
  if [ -z "$SLOT" ]; then
    slot_raw=$(getprop ro.boot.slot 2>/dev/null);
    [ -n "$slot_raw" ] && SLOT="_$slot_raw";
  fi;
fi;
case "$SLOT" in
  _a|_b) ;;
  *) abort "cannot determine active slot" ;;
esac;

BACKUP_DIR=/sdcard/m2381-ak3-backup-$(date +%Y%m%d-%H%M%S);
RELEASE=@RELEASE@;
PAYLOAD_ID=@PAYLOAD_ID@;

m2381_backup() {
  local part="$1" blk="/dev/block/by-name/$1$SLOT";
  dd if="$blk" of="$BACKUP_DIR/$part$SLOT.img" bs=1048576 2>/dev/null ||
    abort "backup $part$SLOT failed";
  ui_print "  backup  $part$SLOT -> $BACKUP_DIR/$part$SLOT.img";
}

m2381_write() {
  local img="$1" part="$2" blk="/dev/block/by-name/$2$SLOT";
  [ -f "$AKHOME/images/$img" ] || abort "missing images/$img in package";
  [ -b "$blk" ] || abort "$part$SLOT block device not found";
  dd if="$AKHOME/images/$img" of="$blk" bs=1048576 || abort "write $part$SLOT failed";
  sync || abort "sync $part$SLOT failed";
  ui_print "  flashed images/$img -> $blk";
}

ui_print " ";
ui_print "=== Meizu 20 @KERNEL_NAME@ installer ===";
ui_print "target release: $RELEASE";
ui_print "current kernel: $(uname -r)";
ui_print "slot: $SLOT";
ui_print " ";

ui_print "=== [1/7] stage runtime modules into /data ===";
[ "$(getprop sys.boot_completed)" = 1 ] && [ -d /data/adb ] ||
  abort "wait for a rooted Android system to finish booting before installing";
awk '$2 == "/data" && $4 !~ /(^|,)checkpoint=disable([,:]|$)/ { ready = 1 } END { exit !ready }' /proc/mounts ||
  abort "/data is unavailable or checkpointing is disabled";

exec 9>/data/adb/.m2381-ak3.lock || abort "cannot open install lock";
flock -n 9 || abort "another Meizu 20 AK3 install is in progress";

PAYLOAD=/data/adb/m2381_kernel_6.18@MODE@;
WORK=$(mktemp -d /data/adb/.m2381-payload.XXXXXX) || abort "cannot create payload staging directory";
PAYLOAD_STAGE=$WORK/new;
mkdir "$PAYLOAD_STAGE" || abort "cannot create $PAYLOAD_STAGE";
tar -xf "$AKHOME/payload/data-modules.tar" -C "$PAYLOAD_STAGE" || abort "extract data-modules.tar failed";
chmod 0755 "$PAYLOAD_STAGE/loader.sh" "$PAYLOAD_STAGE/fastmod" || abort "set payload permissions failed";

m2381_verify_payload() (
  cd "$1" && manifest=$(sha256sum < SHA256SUMS) &&
    [ "${manifest%% *}" = "$PAYLOAD_ID" ] &&
    [ "$(cat kernel.release)" = "$RELEASE" ] &&
    sha256sum -c SHA256SUMS >/dev/null;
)
m2381_verify_payload "$PAYLOAD_STAGE" || abort "payload verification failed";
for file in ksud init.m2381-gki.rc 00-m2381-618-loader.sh 00-m2381-payload-cleanup.sh; do
  [ -s "$AKHOME/payload/$file" ] || abort "missing payload/$file";
done;
ui_print "  verified $(wc -l < "$PAYLOAD_STAGE/modules.load") runtime modules";
ui_print " ";
ui_print "=== [2/7] verify and back up current partitions ===";
for part in boot init_boot vendor_boot dtbo; do
  [ -s "$AKHOME/images/$part.img" ] || abort "missing images/$part.img in package";
  [ -b "/dev/block/by-name/$part$SLOT" ] || abort "$part$SLOT block device not found";
done;
mkdir -p "$BACKUP_DIR" || abort "cannot create $BACKUP_DIR";
for part in boot init_boot vendor_boot dtbo; do
  m2381_backup "$part";
done;
sync || abort "sync partition backups failed";
ui_print "  rollback: fastboot flash boot$SLOT $BACKUP_DIR/boot$SLOT.img (etc.)";

ui_print " ";
ui_print "=== [3/7] prepare ksud and the runtime hooks ===";
KSUD=/data/adb/ksud;
KSUD_VERSION=$("$KSUD" --version 2>/dev/null);
if printf '%s\n' "$KSUD_VERSION" | grep -Eq 'uapi: 6([^[:digit:]]|$)'; then
  ui_print "  kept $KSUD_VERSION";
else
  if [ -f "$KSUD" ]; then
    cp -a "$KSUD" "$KSUD.bak-m2381-ak3" || abort "backup ksud failed";
  fi;
  cp "$AKHOME/payload/ksud" "$WORK/ksud" &&
    chmod 0755 "$WORK/ksud" || abort "stage ksud failed";
  chcon u:object_r:ksu_file:s0 "$WORK/ksud" 2>/dev/null || true;
  mv -f "$WORK/ksud" "$KSUD" || abort "install ksud failed";
  ui_print "  installed bundled ksud (uapi 6)";
fi;

ui_print " ";
mkdir -p /data/adb/post-fs-data.d || abort "cannot create post-fs-data.d";
HOOK=/data/adb/post-fs-data.d/00-m2381-618-loader.sh;
if [ -f "$HOOK" ]; then
  cp -p "$HOOK" "$BACKUP_DIR/" || abort "backup of previous hook failed";
  if [ ! -f /data/adb/.m2381-legacy-loader.sh ] &&
    ! grep -Fxq '# M2381 AK3 payload dispatcher' "$HOOK"; then
    cp -p "$HOOK" /data/adb/.m2381-legacy-loader.sh || abort "preserve legacy loader failed";
  fi;
fi;
HOOK_STAGE=$(mktemp /data/adb/post-fs-data.d/.m2381-loader.XXXXXX) || abort "cannot stage hook";
cp -f "$AKHOME/payload/00-m2381-618-loader.sh" "$HOOK_STAGE" &&
  chmod 0755 "$HOOK_STAGE" || abort "stage hook failed";
ui_print "  $HOOK";

ui_print " ";
ui_print "=== [4/7] install first-stage init rc into /metadata ===";
if [ ! -d /metadata ]; then
  ui_print "  /metadata not mounted, trying to mount";
  mount /metadata 2>/dev/null;
fi;
[ -d /metadata ] || abort "/metadata unavailable";
mkdir -p /metadata/m2381-gki61832 || abort "cannot create /metadata/m2381-gki61832";
cp -f "$AKHOME/payload/init.m2381-gki.rc" /metadata/m2381-gki61832/ || abort "copy init rc failed";
chmod 0644 /metadata/m2381-gki61832/init.m2381-gki.rc || abort "set init rc permissions failed";
sync || abort "sync staged payload, hook and init rc failed";
ui_print "  /metadata/m2381-gki61832/init.m2381-gki.rc";

ui_print " ";
ui_print "=== [5/7] flash dtbo$SLOT (6.18 overlay table) ===";
m2381_write dtbo.img dtbo;

ui_print " ";
ui_print "=== [6/7] flash init_boot$SLOT ===";
m2381_write init_boot.img init_boot;

ui_print " ";
ui_print "=== [7/7] flash vendor_boot$SLOT + boot$SLOT ===";
m2381_write vendor_boot.img vendor_boot;
m2381_write boot.img boot;

# Retain the installed payload until all four images have been written.
if [ -e "$PAYLOAD" ] || [ -L "$PAYLOAD" ]; then
  mv -T "$PAYLOAD" "$WORK/previous" || abort "cannot move previous payload aside";
fi;
if ! mv -T "$PAYLOAD_STAGE" "$PAYLOAD"; then
  [ ! -e "$WORK/previous" ] || mv -T "$WORK/previous" "$PAYLOAD";
  abort "activate payload failed";
fi;
mv -f "$HOOK_STAGE" "$HOOK" || abort "activate hook failed";
CLEANUP=/data/adb/boot-completed.d/00-m2381-payload-cleanup.sh;
mkdir -p /data/adb/boot-completed.d || abort "cannot create boot-completed.d";
CLEANUP_STAGE=$(mktemp /data/adb/boot-completed.d/.m2381-cleanup.XXXXXX) || abort "cannot stage cleanup hook";
cp -f "$AKHOME/payload/00-m2381-payload-cleanup.sh" "$CLEANUP_STAGE" &&
  chmod 0755 "$CLEANUP_STAGE" &&
  mv -f "$CLEANUP_STAGE" "$CLEANUP" || abort "activate cleanup hook failed";
rm -rf "$WORK" || abort "remove temporary payload files failed";
sync || abort "sync active payload and hook failed";
ui_print "  active payload: $PAYLOAD";


ui_print " ";
ui_print "=== install complete ===";
ui_print "  kernel : @RELEASE@ (@KERNEL_NAME@)";
ui_print "  backup : $BACKUP_DIR";
ui_print "  reboot to apply. verify with:";
ui_print "    adb shell uname -r";
ui_print "    adb shell su -c 'tail $PAYLOAD/load.log'";
ui_print "    adb logcat -d -s m2381-loader";
ui_print " ";

