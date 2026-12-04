#!/usr/bin/env python3
"""Check the module layout and protected exports of the official GKI."""

import ast
import re
import subprocess
import sys
from pathlib import Path


def module_size(path, readelf):
    sections = subprocess.check_output([readelf, "-SW", path], text=True)
    match = re.search(
        r"^\s*\[\s*\d+\]\s+\.gnu\.linkonce\.this_module\s+PROGBITS\s+"
        r"[0-9a-f]+\s+[0-9a-f]+\s+([0-9a-f]+)\s",
        sections,
        re.MULTILINE,
    )
    if not match:
        raise ValueError(f"{path}: missing the struct module section")
    return int(match[1], 16)


def export_labels(path, llvm_nm, prefix):
    symbols = subprocess.check_output([llvm_nm, "--defined-only", "--just-symbol-name", path], text=True)
    return {name.removeprefix(prefix) for name in symbols.splitlines() if name.startswith(prefix)}


def task_member_offsets(path):
    layout = subprocess.check_output(
        ["pahole", "-F", "dwarf", "-C", "task_struct", path], text=True
    )
    fields = ("flags", "real_cred", "cred", "signal", "seccomp", "thread")
    offsets = {}
    for field in fields:
        pattern = r"\b" + field + r";\s*/\*\s+(\d+)\s+\d+\s*\*/"
        match = re.search(pattern, layout)
        if not match:
            raise ValueError(f"{path}: cannot read task_struct.{field} from DWARF")
        offsets[field] = int(match[1])
    return offsets


def verify_task_layout(vmlinux, objects):
    expected = task_member_offsets(vmlinux)
    mismatches = []
    for obj in objects:
        actual = task_member_offsets(obj)
        mismatches.extend(
            f"{Path(obj).name}: task_struct.{field} offset {actual[field]}, Google GKI offset {offset}"
            for field, offset in expected.items()
            if actual[field] != offset
        )
    if mismatches:
        raise SystemExit("\n".join(mismatches))
    print(f"task_struct offsets match the official GKI for {len(objects)} objects")


def print_protected_arm64_modules(source):
    # Match common_kernel_protected_module_names in the official ACK BUILD.bazel.
    starlark = ast.parse(Path(source).read_text())
    lists = {
        statement.targets[0].id: ast.literal_eval(statement.value)
        for statement in starlark.body
        if isinstance(statement, ast.Assign) and isinstance(statement.value, ast.List)
    }
    protected = set(
        lists["_COMMON_GKI_MODULES_LIST"]
        + lists["_ARM64_GKI_MODULES_LIST"]
        + lists["_KUNIT_FRAMEWORK_MODULES"]
        + lists["_KUNIT_COMMON_MODULES_LIST"]
        + lists["_KUNIT_CLK_MODULES_LIST"]
    )
    protected.difference_update(lists["_COMMON_UNPROTECTED_MODULES_LIST"])
    for module in sorted(protected):
        print(module.removesuffix(".ko"))


if __name__ == "__main__":
    if sys.argv[1] == "--protected-module-list":
        print_protected_arm64_modules(sys.argv[2])
        sys.exit(0)
    if sys.argv[1] == "--task-layout":
        verify_task_layout(sys.argv[2], sys.argv[3:])
        sys.exit(0)

    readelf, vmlinux, signed_dir, early, late, lkm = sys.argv[1:]
    signed_modules = sorted(Path(signed_dir).glob("*.ko"))
    expected_sizes = {module_size(path, readelf) for path in signed_modules}
    if len(expected_sizes) != 1:
        raise SystemExit(f"inconsistent official module object sizes: {expected_sizes}")
    expected, = expected_sizes
    modules = sorted(Path(early).glob("*.ko")) + sorted(Path(late).glob("*.ko")) + [Path(lkm)]
    llvm_nm = Path(readelf).with_name("llvm-nm")
    protected = export_labels(vmlinux, llvm_nm, "__kexporttab_")
    if not protected:
        raise SystemExit("no protected export labels in the official GKI vmlinux")
    signed_names = {path.name for path in signed_modules}
    matches = True
    for path in modules:
        size = module_size(path, readelf)
        if size != expected:
            print(f"{path.name}: struct module is {size} bytes, Google GKI requires {expected}", file=sys.stderr)
            matches = False
        if path.name in signed_names:
            continue
        invalid = export_labels(path, llvm_nm, "__ksymtab_") & protected
        if invalid:
            print(f"{path.name} exports protected symbols: {', '.join(sorted(invalid))}", file=sys.stderr)
            matches = False
    if not matches:
        raise SystemExit(1)
    print(f"{len(modules)} module objects match the official {expected}-byte struct module")
    print(f"Checked {len(protected)} protected symbols against the source-built exports")
