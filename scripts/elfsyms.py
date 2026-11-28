#!/usr/bin/env python3
"""Dynamic symbols of ELF64 little-endian libraries, with no tool but Python.

    elfsyms.py undefined LIB              the undefined dynamic symbols of LIB
    elfsyms.py check MOD LIB...           MOD's undefined symbols that none of LIB... define (Rust ones only)
    elfsyms.py diff A B                   the undefined symbols in one and not the other
"""
import struct
import sys


def dynsyms(path):
    data = open(path, "rb").read()
    if data[:4] != b"\x7fELF" or data[4] != 2 or data[5] != 1:
        raise SystemExit(f"{path}: not ELF64 little-endian")
    shoff, = struct.unpack_from("<Q", data, 0x28)
    shentsize, shnum = struct.unpack_from("<HH", data, 0x3A)
    sections = [struct.unpack_from("<IIQQQQIIQQ", data, shoff + i * shentsize) for i in range(shnum)]
    defined, undefined = set(), set()
    for s in sections:
        if s[1] != 11:  # SHT_DYNSYM
            continue
        strtab = sections[s[6]]
        for off in range(s[4], s[4] + s[5], s[9]):
            name_off, info, other, shndx, value, size = struct.unpack_from("<IBBHQQ", data, off)
            end = data.index(b"\0", strtab[4] + name_off)
            name = data[strtab[4] + name_off:end].decode("utf-8", "replace")
            if not name:
                continue
            (undefined if shndx == 0 else defined).add(name)
    return defined, undefined


def rust(name):
    return name.startswith(("_ZN", "_R"))


if __name__ == "__main__":
    mode = sys.argv[1]
    if mode == "undefined":
        for name in sorted(dynsyms(sys.argv[2])[1]):
            print(name)
    elif mode == "check":
        _, need = dynsyms(sys.argv[2])
        have = set()
        for lib in sys.argv[3:]:
            have |= dynsyms(lib)[0]
        need = {n for n in need if rust(n)}
        missing = sorted(need - have)
        print(f"{len(need)} Rust symbols needed, {len(need) - len(missing)} found, {len(missing)} missing")
        for name in missing[:50]:
            print("  missing:", name)
    elif mode == "diff":
        a, b = dynsyms(sys.argv[2])[1], dynsyms(sys.argv[3])[1]
        print(f"undefined: {len(a)} vs {len(b)}; only in first {len(a - b)}, only in second {len(b - a)}")
        for name in sorted(a - b)[:30]:
            print("  first only:", name)
        for name in sorted(b - a)[:30]:
            print("  second only:", name)
