#!/usr/bin/env bash
# Apply shared M2381 hardware DTB overrides for both lts and gki modes.
set -euo pipefail

DTB_PATH="${1:?usage: $0 <dtb-path>}"
[ -s "$DTB_PATH" ] || { echo "ERROR: missing DTB: $DTB_PATH" >&2; exit 1; }
command -v fdtput >/dev/null 2>&1 || { echo "ERROR: fdtput not found (install device-tree-compiler)" >&2; exit 1; }

# Declare 3 xHCI interrupters on dwc3@a600000 (/bits/ 16 <3> -> [00 03])
# so standalone/dwc3 can allocate secondary interrupter 2 for USB-C audio offload.
fdtput -t bx "$DTB_PATH" /soc/ssusb@a600000/dwc3@a600000 num-hc-interrupters 00 03
