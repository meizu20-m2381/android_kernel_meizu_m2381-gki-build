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


ETE_REQUIRED_MODULES = {
    "coresight-funnel.ko", "coresight-replicator.ko", "coresight-etm4x.ko",
}
ETE_OPTIONAL_MODULES = {"coresight-trbe.ko"}
LTS_OPTIONAL_ONDEMAND_MODULES = {"m2381_perf_watch.ko", "m2381_burst_cap.ko"}


def verify(package, image, mode, release, signed_dir, allow_ete_extra=False):
    if allow_ete_extra and mode != "lts":
        raise ValueError("--allow-ete-extra is only supported in lts mode")
    with zipfile.ZipFile(package) as archive:
        if bad_entry := archive.testzip():
            raise ValueError(f"ZIP CRC failed for {bad_entry}")

        for partition in ("boot", "init_boot", "vendor_boot", "dtbo"):
            if not archive.getinfo(f"images/{partition}.img").file_size:
                raise ValueError(f"empty image for {partition}")
        for runtime_file in (
            "payload/init.m2381-gki.rc",
            "payload/m2381-618-loader.sh",
            "payload/m2381-payload-cleanup.sh",
            "payload/m2381-loglevel.sh",
        ):
            if not archive.getinfo(runtime_file).file_size:
                raise ValueError(f"empty runtime file {runtime_file}")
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
        payload_modules = {name for name in files if name.endswith(".ko")}
        unlisted_modules = payload_modules - set(requested)
        allowed_optional = LTS_OPTIONAL_ONDEMAND_MODULES if mode == "lts" else set()
        leaked_optional = set(requested) & allowed_optional
        if leaked_optional:
            raise ValueError(f"optional on-demand modules must not be in modules.load: {sorted(leaked_optional)}")
        if allow_ete_extra:
            leaked_ete = set(requested) & (ETE_REQUIRED_MODULES | ETE_OPTIONAL_MODULES)
            if leaked_ete:
                raise ValueError(f"ETE modules must not be in modules.load: {sorted(leaked_ete)}")
            missing_ete = ETE_REQUIRED_MODULES - unlisted_modules
            if missing_ete:
                raise ValueError(f"missing on-demand ETE payload modules: {sorted(missing_ete)}")
            unexpected = unlisted_modules - ETE_REQUIRED_MODULES - ETE_OPTIONAL_MODULES - allowed_optional
            if unexpected:
                raise ValueError(f"unlisted payload modules: {sorted(unexpected)}")
        elif unlisted_modules - allowed_optional:
            raise ValueError("modules.load does not match the payload modules")
        if len(requested) != len(set(requested)) or not set(requested) <= payload_modules:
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
    args = sys.argv[1:]
    allow_ete_extra = "--allow-ete-extra" in args
    args = [arg for arg in args if arg != "--allow-ete-extra"]
    package, image, mode, release, *signed = args
    verify(Path(package), Path(image), mode, release, Path(signed[0]) if signed else None,
           allow_ete_extra)
