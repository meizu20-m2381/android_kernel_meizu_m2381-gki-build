#!/usr/bin/env bash
# Validate the final staged modules against the kernel that will load them.
set -euo pipefail

early=$1/lib/modules
late=$2
release=$3
symvers=$4
builtin_dir=$5

root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
modules=$root/lib/modules/$release
mkdir -p "$modules"
for ko in "$early"/*.ko "$late"/*.ko; do
    dest=$modules/${ko##*/}
    if [ -e "$dest" ]; then
        cmp "$ko" "$dest"
    else
        cp "$ko" "$dest"
    fi
done
cp "$builtin_dir"/modules.builtin{,.modinfo} "$modules/"
touch "$modules/modules.order"
awk '$3 == "vmlinux"' "$symvers" > "$root/vmlinux.symvers"
test -s "$root/vmlinux.symvers"
depmod -ae -E "$root/vmlinux.symvers" -b "$root" "$release" 2>&1 | tee "$root/depmod.log"
if grep -Ei 'needs unknown symbol|disagrees about version|cycle detected' "$root/depmod.log"; then
    echo 'Packaged modules failed the dependency or symbol CRC check' >&2
    exit 1
fi

# First-stage Android modprobe only has the vendor ramdisk.
while read -r entry dependencies; do
    name=${entry%:}
    [ -f "$early/${name##*/}" ] || continue
    for dep in $dependencies; do
        if [ ! -f "$early/${dep##*/}" ]; then
            echo "${name##*/} in vendor_boot needs ${dep##*/} from the runtime payload" >&2
            exit 1
        fi
    done
done < "$modules/modules.dep"

# The GKI marks some exports with KSYM_FLAG_PROTECTED; an unsigned module that
# imports one is rejected at insmod time with -EACCES (kernel/module/main.c:
# is_protected && !sig_ok).  The ABI gate only inspects exports, so check
# imports here against the flag table of the kernel that will load them.
if [ -f "$builtin_dir/vmlinux" ]; then
    python3 "$(dirname "$0")/check-protected-imports.py" \
        --vmlinux "$builtin_dir/vmlinux" \
        --signed-dir "$builtin_dir/signed-sysdlkm" \
        "$early"/*.ko "$late"/*.ko
else
    echo "protected-export import check skipped: $builtin_dir/vmlinux not found"
fi
