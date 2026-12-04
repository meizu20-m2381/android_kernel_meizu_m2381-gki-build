#!/usr/bin/env python3
"""Check the bytes and payload metadata in the ZIP that will be uploaded."""

import hashlib
import io
import re
import struct
import sys
import tarfile
import zipfile
from pathlib import Path


def verify(package, image, mode, release, signed_dir):
    with zipfile.ZipFile(package) as archive:
        if bad_entry := archive.testzip():
            raise ValueError(f"ZIP CRC failed for {bad_entry}")

        for partition in ("boot", "init_boot", "vendor_boot", "dtbo"):
            if not archive.getinfo(f"images/{partition}.img").file_size:
                raise ValueError(f"empty image for {partition}")
        if not archive.getinfo("payload/ksud").file_size:
            raise ValueError("empty ksud fallback")

        boot = archive.read("images/boot.img")
        kernel_size, ramdisk_size = struct.unpack_from("<II", boot, 8)
        version, = struct.unpack_from("<I", boot, 40)
        if boot[:8] != b"ANDROID!" or version != 4 or ramdisk_size:
            raise ValueError("boot.img must have a v4 header and no generic ramdisk")
        kernel = boot[4096:4096 + kernel_size]
        if kernel != image.read_bytes():
            raise ValueError("boot.img kernel differs from the selected Image")
        kernel_version = re.search(rb"Linux version ([^\s]+)", kernel)
        if not kernel_version or kernel_version.group(1).decode() != release:
            raise ValueError("boot.img kernel version differs from the declared release")
        cmdline = boot[44:1580].split(b"\0", 1)[0].decode().split()

        with tarfile.open(fileobj=io.BytesIO(archive.read("payload/data-modules.tar"))) as tar:
            files = {}
            for entry in tar:
                name = entry.name.removeprefix("./")
                if not entry.isfile() or name in files or "/" in name:
                    raise ValueError(f"unexpected payload entry {entry.name}")
                files[name] = tar.extractfile(entry).read()

        manifest = files["SHA256SUMS"]
        expected_names = {"kernel.release", "modules.load", "loader.sh", "fastmod"}
        expected_names.update(name for name in files if name.endswith(".ko"))
        manifest_names = set()
        for row in manifest.decode().splitlines():
            digest, name = row.split("  ", 1)
            if name in manifest_names or hashlib.sha256(files[name]).hexdigest() != digest:
                raise ValueError(f"payload hash failed for {name}")
            manifest_names.add(name)
        if manifest_names != expected_names or set(files) != expected_names | {"SHA256SUMS"}:
            raise ValueError("payload manifest and file list differ")
        requested = files["modules.load"].decode().splitlines()
        if len(requested) != len(set(requested)) or set(requested) != {
            name for name in files if name.endswith(".ko")
        }:
            raise ValueError("modules.load does not match the payload modules")
        if files["kernel.release"].decode().strip() != release:
            raise ValueError("payload kernel release differs from the selected build")

        identifier = hashlib.sha256(manifest).hexdigest()
        if f"androidboot.m2381_kernel={mode}" not in cmdline or \
                f"androidboot.m2381_payload={identifier}" not in cmdline:
            raise ValueError("boot.img does not select this payload ID and mode")
        installer = archive.read("anykernel.sh").decode()
        for binding in (f"PAYLOAD_ID={identifier};", f"RELEASE={release};",
                        f"PAYLOAD=/data/adb/m2381_kernel_6.18{mode};"):
            if binding not in installer:
                raise ValueError(f"installer is missing {binding}")

        if mode == "gki":
            signed = sorted(signed_dir.glob("*.ko"))
            if not signed:
                raise ValueError("missing the official signed GKI modules")
            for module in signed:
                if files[module.name] != module.read_bytes():
                    raise ValueError(f"official module changed: {module.name}")
            print(f"Google Image and {len(signed)} signed modules match byte for byte")
        print(f"{mode}: {release}, {len(requested)} runtime modules, SHA-256 {identifier}")


if __name__ == "__main__":
    package, image, mode, release, *signed = sys.argv[1:]
    verify(Path(package), Path(image), mode, release, Path(signed[0]) if signed else None)
