#!/usr/bin/env bash
set -euo pipefail

# The validated builds used about 13 GiB after runner cleanup.
# Leave headroom for a larger checkout, toolchain, or build.
df -h "$GITHUB_WORKSPACE"
available_kib=$(df -Pk "$GITHUB_WORKSPACE" | awk 'NR == 2 {print $4}')
if (( available_kib < 35 * 1024 * 1024 )); then
  echo "Less than 35 GiB available; clearing unused runner SDKs"
  sudo rm -rf /usr/share/dotnet /usr/local/lib/android /opt/ghc /opt/hostedtoolcache/CodeQL
  df -h "$GITHUB_WORKSPACE"
fi

sudo apt-get update
sudo apt-get install -y \
  bc bison build-essential cpio device-tree-compiler flex libdw-dev libelf-dev libssl-dev \
  ccache kmod lz4 pahole python3 rsync unzip zip zlib1g-dev zstd curl git "$@"

git init -q tools-mkbootimg
git -C tools-mkbootimg fetch --depth=1 https://android.googlesource.com/platform/system/tools/mkbootimg "$MKBOOTIMG_REF"
git -C tools-mkbootimg checkout --detach FETCH_HEAD
chmod +x tools-mkbootimg/{mkbootimg.py,unpack_bootimg.py}
ln -s mkbootimg.py tools-mkbootimg/mkbootimg
ln -s unpack_bootimg.py tools-mkbootimg/unpack_bootimg
tools-mkbootimg/mkbootimg --help >/dev/null
tools-mkbootimg/unpack_bootimg --help >/dev/null
echo "$PWD/tools-mkbootimg" >> "$GITHUB_PATH"
