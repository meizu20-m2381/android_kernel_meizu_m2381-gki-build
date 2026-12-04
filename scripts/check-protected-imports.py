#!/usr/bin/env python3
"""Fail if an unsigned module imports a symbol the GKI kernel protects.

Google's GKI marks some exports with KSYM_FLAG_PROTECTED (bit 1 of the
per-export flag byte).  kernel/module/main.c rejects such an import with
-EACCES when the module has no trusted signature:

    if (fsa.is_protected && !mod->sig_ok)
            return ERR_PTR(-EACCES);

The offline ABI check only looks at *exports* (__kexporttab_), so a vendor
module importing a protected symbol still passes every existing gate and only
fails at insmod time (observed: frpc_adsprpc -> __root_device_register, which
also takes msm_eva down through the missing dependency).

Modules that ship as Google-signed originals legitimately have sig_ok=true, so
a byte-identical copy from --signed-dir is skipped.

usage: check-protected-imports.py --vmlinux <vmlinux> [--signed-dir <dir>] <ko>...
"""
import hashlib
import os
import struct
import sys

PROTECTED_BIT = 0x02


class Elf:
    def __init__(self, path):
        self.path = path
        with open(path, 'rb') as f:
            self.data = f.read()
        d = self.data
        if d[:4] != b'\x7fELF' or d[4] != 2:
            raise SystemExit(f'{path}: not an ELF64 file')
        self.endian = '<' if d[5] == 1 else '>'
        e = self.endian
        e_shoff, = struct.unpack_from(e + 'Q', d, 0x28)
        shentsize, shnum, shstrndx = struct.unpack_from(e + 'HHH', d, 0x3A)
        self.sections = []
        for i in range(shnum):
            off = e_shoff + i * shentsize
            fields = struct.unpack_from(e + 'IIQQQQIIQQ', d, off)
            self.sections.append(dict(name_off=fields[0], type=fields[1],
                                      addr=fields[3], offset=fields[4],
                                      size=fields[5], link=fields[6],
                                      entsize=fields[9]))
        shstr = self.sections[shstrndx]
        table = d[shstr['offset']:shstr['offset'] + shstr['size']]
        for s in self.sections:
            end = table.find(b'\0', s['name_off'])
            s['name'] = table[s['name_off']:end].decode('utf-8', 'replace')

    def symbols(self):
        """Yield (name, shndx, value) for the first SHT_SYMTAB."""
        symtab = next((s for s in self.sections if s['type'] == 2), None)
        if symtab is None:
            return
        strtab = self.sections[symtab['link']]
        stab = self.data[strtab['offset']:strtab['offset'] + strtab['size']]
        ent = symtab['entsize'] or 24
        for i in range(symtab['size'] // ent):
            off = symtab['offset'] + i * ent
            name_off, _info, _other, shndx, value, _size = \
                struct.unpack_from(self.endian + 'IBBHQQ', self.data, off)
            if name_off == 0:
                continue
            end = stab.find(b'\0', name_off)
            yield stab[name_off:end].decode('utf-8', 'replace'), shndx, value

    def byte_at(self, shndx, value):
        sec = self.sections[shndx]
        pos = sec['offset'] + (value - sec['addr'])
        return self.data[pos]


def protected_set(vmlinux):
    """Return (protected names, number of exports that carry a flag byte).

    A self-built LTS kernel may mark nothing as protected; that is fine as long
    as the flag table itself exists.
    """
    elf = Elf(vmlinux)
    out = set()
    total = 0
    for name, shndx, value in elf.symbols():
        if shndx == 0 or not name.startswith('__flags_'):
            continue
        total += 1
        if elf.byte_at(shndx, value) & PROTECTED_BIT:
            out.add(name[len('__flags_'):])
    if total == 0:
        raise SystemExit(f'{vmlinux}: no __flags_* symbols; '
                         'is this a kernel vmlinux?')
    return out, total


def imports(path):
    elf = Elf(path)
    return {name for name, shndx, _value in elf.symbols() if shndx == 0}


def signed_names(directory):
    if not directory or not os.path.isdir(directory):
        return {}
    out = {}
    for entry in os.listdir(directory):
        full = os.path.join(directory, entry)
        if os.path.isfile(full) and entry.endswith('.ko'):
            with open(full, 'rb') as f:
                out.setdefault(entry, set()).add(
                    hashlib.sha256(f.read()).hexdigest())
    return out


def main():
    args = sys.argv[1:]
    vmlinux = signed_dir = None
    modules = []
    while args:
        a = args.pop(0)
        if a == '--vmlinux':
            vmlinux = args.pop(0)
        elif a == '--signed-dir':
            signed_dir = args.pop(0)
        else:
            modules.append(a)
    if not vmlinux or not modules:
        raise SystemExit(__doc__)

    protected, total = protected_set(vmlinux)
    signed = signed_names(signed_dir)
    failures = 0
    checked = 0
    skipped = 0
    for path in modules:
        base = os.path.basename(path)
        if base in signed:
            with open(path, 'rb') as f:
                if hashlib.sha256(f.read()).hexdigest() in signed[base]:
                    skipped += 1
                    continue
        hits = imports(path) & protected
        checked += 1
        if hits:
            failures += 1
            print(f'{base}: imports protected symbols: '
                  f'{", ".join(sorted(hits))}', file=sys.stderr)

    if failures:
        print(f'{failures} of {checked} modules import protected symbols; '
              'unsigned modules cannot load them', file=sys.stderr)
        return 1
    print(f'{checked} modules checked against {len(protected)} protected '
          f'of {total} flagged exports, none imported '
          f'({skipped} Google-signed modules skipped)')
    return 0


if __name__ == '__main__':
    sys.exit(main())
