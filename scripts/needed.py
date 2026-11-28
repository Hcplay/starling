#!/usr/bin/env python3
"""Copies into JNI the shared libraries the executables already there need (their NEEDED closure), from the Termux
folders given. A versioned name (libz.so.1) is not a name the package manager extracts (lib*.so only): such a
library gets a plain name and every file that needs it is patched (patchelf). Prints the system libraries left out.

    needed.py JNI LIBDIR...
"""
import re
import shutil
import subprocess
import sys
from pathlib import Path

jni, dirs = Path(sys.argv[1]), [Path(d) for d in sys.argv[2:]]


def needed(f: Path) -> list[str]:
    out = subprocess.run(["readelf", "-d", str(f)], capture_output=True, text=True).stdout
    return re.findall(r"\(NEEDED\)\s+Shared library: \[(.+?)\]", out)


have, renamed, system = {}, {}, set()
pending = sorted(jni.iterdir())
while pending:
    f = pending.pop()
    for name in needed(f):
        if name in have or name in system:
            continue
        src = next((d / name for d in dirs if (d / name).exists()), None)
        if src is None:
            system.add(name)
            continue
        plain = re.fullmatch(r"lib[\w.+-]*\.so", name) and ".so." not in name
        new = name if plain else "lib" + re.sub(r"\W", "_", name.removeprefix("lib")) + ".so"
        shutil.copy2(src.resolve(), jni / new)
        have[name] = new
        if new != name:
            renamed[name] = new
        pending.append(jni / new)
for name, new in renamed.items():
    subprocess.run(["patchelf", "--set-soname", new, str(jni / new)], check=True)
if renamed:
    for f in sorted(jni.iterdir()):
        args = [x for name, new in renamed.items() if name in needed(f) for x in ("--replace-needed", name, new)]
        if args:
            subprocess.run(["patchelf", *args, str(f)], check=True)
print("system libraries:", " ".join(sorted(system)))
print("renamed:", renamed)
for f in sorted(jni.iterdir(), key=lambda p: -p.stat().st_size):
    print(f"{f.stat().st_size / 1e6:9.1f} MB  {f.name}")
print(f"{sum(f.stat().st_size for f in jni.iterdir()) / 1e6:9.1f} MB  total")
