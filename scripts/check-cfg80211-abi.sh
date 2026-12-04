#!/usr/bin/env bash
set -euo pipefail
provider=$1
driver=$2
# PAHOLE lets a caller pick a pahole that can read compressed DWARF sections.
pahole=${PAHOLE:-pahole}

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
for type in cfg80211_ops wiphy; do
    "$pahole" -F dwarf -C "$type" "$provider" > "$work/provider"
    "$pahole" -F dwarf -C "$type" "$driver" > "$work/driver"
    grep -Fxq "struct $type {" "$work/provider"
    grep -Fxq "struct $type {" "$work/driver"
    diff -u --label "cfg80211: $type" --label "Kiwi: $type" "$work/provider" "$work/driver"
done
echo "Kiwi and cfg80211 agree on struct cfg80211_ops and struct wiphy"
