#!/usr/bin/env python3
"""Turns the logged rustc calls of sdk_build.py into a bundle the phone can replay.

    sdk_pack.py rustc-calls.jsonl MOD_CRATE NDK_SYSROOT_LIB OUT_DIR

Why a replay: the mod API reads three proc macros (serde_derive, bytemuck_derive, sunrise-mod-api-macros). On the
CI runner they are x86-64 libraries the phone's rustc cannot dlopen, and each crate's metadata names its macros by
a hash that includes the triple they were built for, so the phone has to build the macros (and every crate above
them) itself. The rest (the std the APK builds with -Zbuild-std, libc, cfg-if...) is copied as CI built it.

OUT_DIR gets:
  root/...            every file the replay reads, at its CI path under root/ (sources, build-script outputs, the
                      CI-built crates the phone keeps, the linker's inputs)
  ref/                the CI-built mod and API libraries, to compare symbols with the phone's
  replay-full.tmpl    the rebuilt crates then the mod, @SDK@/@RUSTC@/@SYSROOT@/@LINK@ to substitute on the phone
  replay-naive.tmpl   the mod alone against everything CI built (expected to fail on the x86-64 macros)
  ci-outputs.txt      the CI outputs of the rebuilt crates (removed before the full replay)
  plan.json, sizes.txt
"""
import json
import os
import re
import shlex
import shutil
import sys
from pathlib import Path

log, mod_crate, ndk_lib, out = Path(sys.argv[1]), sys.argv[2], Path(sys.argv[3]), Path(sys.argv[4])
PREFIXES = ("/home/runner/", "/usr/local/lib/android/", "/opt/hostedtoolcache/")
units = []
for line in log.read_text(encoding="utf-8").splitlines():
    call = json.loads(line)
    a = call["args"]
    name = a[a.index("--crate-name") + 1]
    if (name in ("build_script_build", "___") or "--out-dir" not in a
            or any(x == "--print" or x.startswith("--print=") or x == "-vV" for x in a)):
        continue
    types = [a[i + 1] for i, x in enumerate(a) if x == "--crate-type"]
    opt = lambda key: next((a[i + 1] for i, x in enumerate(a) if x == key), None)
    extra = next((x.split("=", 1)[1] for i, x in enumerate(a) if a[i - 1] == "-C" and x.startswith("extra-filename=")), "")
    externs = []
    for i, x in enumerate(a):
        if x == "--extern" and "=" in a[i + 1]:
            externs.append(a[i + 1].split("=", 1)[1])
    source = next((x for i, x in enumerate(a) if x.endswith(".rs") and not a[i - 1].startswith("-")), None)
    units.append({"name": name, "types": types, "host": "--target" not in a, "out_dir": opt("--out-dir"),
                  "extra": extra, "externs": externs, "source": source, "call": call})

# Outputs by path, to link units.
def outputs(u):
    d = Path(u["out_dir"])
    stem = f"lib{u['name']}{u['extra']}"
    return [p for p in d.glob(stem + ".*") if p.suffix in (".rlib", ".rmeta", ".so")]

by_output = {}
for u in units:
    u["outputs"] = [str(p) for p in outputs(u)]
    for p in u["outputs"]:
        by_output[p] = u
for u in units:
    u["deps"] = sorted({id(by_output[e]) for e in u["externs"] if e in by_output})
index = {id(u): u for u in units}

macros = [u for u in units if "proc-macro" in u["types"]]
rebuild = set()  # the macros, the host crates they read, and every target crate above one
def closure(u, seen):
    for d in u["deps"]:
        if d not in seen:
            seen.add(d)
            closure(index[d], seen)
    return seen
for m in macros:
    rebuild.add(id(m))
    rebuild |= closure(m, set())
changed = True
while changed:
    changed = False
    for u in units:
        if id(u) not in rebuild and any(d in rebuild for d in u["deps"]):
            rebuild.add(id(u))
            changed = True
# Termux's rustc says "1.100.0 (0ef1bc386 2026-11-09) (built from a source tarball)" and refuses metadata the
# official one wrote ("compiled by an incompatible version of rustc", E0514, seen on the phone 2026-11-28): with
# it, every target crate, the std included, is built on the phone, and the bundle carries no CI binary.
mod = next(u for u in units if u["name"] == mod_crate)
rebuild = closure(mod, set())  # everything the mod reads, host crates (the macros' own) included
rebuild.discard(id(mod))
order = [u for u in units if id(u) in rebuild]
kept = [u for u in units if id(u) not in rebuild and u is not mod and not u["host"]]
print(f"units: {len(units)}; rebuilt on the phone: {len(order)} "
      f"({sum(u['host'] for u in order)} host); kept from CI: {len(kept)}; macros: {[m['name'] for m in macros]}")

root = out / "root"
def mirror(path, ignore=None):
    path = Path(path)
    if not path.exists():
        return 0
    target = root / str(path).lstrip("/")
    if path.is_dir():
        shutil.copytree(path, target, dirs_exist_ok=True, symlinks=False, ignore=ignore)
    else:
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(path, target)
    return 1

def dep_info(u):
    """The files rustc read for a unit, from its dep-info (`<out-dir>/<name><extra>.d`): sources and every
    include_str!/include_bytes! file. Exact, unlike copying the crate's folder."""
    d = Path(u["out_dir"]) / f"{u['name']}{u['extra']}.d"
    if not d.is_file():
        print(f"warning: no dep-info for {u['name']} at {d}")
        return []
    files = set()
    for line in d.read_text(encoding="utf-8").splitlines():
        if ":" not in line or line.startswith("#"):
            continue
        target, _, rest = line.partition(": ")
        for path in re.split(r"(?<!\\) ", rest.strip()):
            path = path.replace("\\ ", " ")
            if path and not path.startswith("/"):
                path = os.path.normpath(os.path.join(u["call"]["cwd"], path))  # workspace crates: relative
            if path.startswith("/"):
                files.add(path)
    return sorted(files)

read = set()
for u in order + [mod]:
    read.update(dep_info(u))
    if u["call"]["env"].get("OUT_DIR"):
        mirror(u["call"]["env"]["OUT_DIR"])
for f in sorted(read):
    mirror(f)
print(f"sources and included files: {len(read)}")
ci_outputs = []
# What the link lines read besides crates: link-arg files (emutls, the NDK's builtins) and -L native folders.
link_files = set()
for u in units:
    a = u["call"]["args"]
    for i, x in enumerate(a):
        if x.startswith("link-arg=") and x[9:].startswith(PREFIXES):
            link_files.add(x[9:])
        if a[i - 1] == "-L" and x.startswith("native="):
            link_files.add(x[7:])
for f in sorted(link_files):
    mirror(f)
mirror(ndk_lib)
(out / "ref").mkdir(parents=True, exist_ok=True)
for p in mod["outputs"] + [p for u in units for p in u["outputs"] if p.endswith(".so") and not u["host"]]:
    shutil.copy2(p, out / "ref" / Path(p).name)

def remap(text):
    for prefix in PREFIXES:
        text = text.replace(prefix, "@SDK@/root" + prefix)
    return text

def command(u, mode):
    """One unit as shell text. @SDK@ stays literal: the phone substitutes it with sed before running."""
    a = list(u["call"]["args"])
    args, i = [], 0
    while i < len(a):
        x = a[i]
        if x.startswith(("--json=", "--error-format", "--color=", "--diagnostic-width")):
            i += 1
            continue
        if x in ("--color", "--error-format", "--json"):
            i += 2
            continue
        if x == "-C" and a[i + 1].startswith("linker="):
            i += 2
            continue
        args.append(remap(x))
        i += 1
    env = {k: remap(v) for k, v in u["call"]["env"].items()
           if not k.startswith(("RUSTC_WRAPPER", "LD_LIBRARY_PATH", "CARGO_MAKEFLAGS", "MAKEFLAGS", "ANDROID_", "CARGO_HOME", "RUSTUP", "PATH", "CARGO_TARGET_", "CC_", "AR_",
                                "CXX_", "CFLAGS", "CXXFLAGS", "BINDGEN", "_CARGO_NDK", "CARGO_NDK", "CLANG_PATH",
                                "CARGO_ENCODED_RUSTFLAGS", "RUSTFLAGS"))}
    cwd = remap(u["call"]["cwd"])
    pieces = ["env"] + [shlex.quote(f"{k}={v}") for k, v in sorted(env.items())]
    pieces += ['"$RUSTC"', "--sysroot", '"$SYSROOT"'] + [shlex.quote(x) for x in args] + ["$LINK"]
    body = " ".join(pieces)
    return (f'echo "[unit] {u["name"]} {"host" if u["host"] else "target"} {",".join(u["types"])}"\n'
            # toybox's date has no %N: seconds since boot, to the hundredth, from /proc/uptime.
            f't0=$(cut -d" " -f1 /proc/uptime)\n'
            f'( cd {shlex.quote(cwd)} && {body} ) || {{ echo "[fail] {u["name"]}"; exit 1; }}\n'
            f't1=$(cut -d" " -f1 /proc/uptime); echo "[time] {u["name"]} $t0 $t1"\n')

head = ('#!/system/bin/sh\n# Generated by sdk_pack.py. Needs SDK, RUSTC, SYSROOT and LINK in the environment.\n'
        'set -u\n')
(out / "replay-sdk.tmpl").write_text(head + "".join(command(u, "sdk") for u in order))
(out / "replay-mod.tmpl").write_text(head + command(mod, "mod"))
(out / "ci-outputs.txt").write_text("\n".join(remap(p) for p in ci_outputs) + "\n")
(out / "plan.json").write_text(json.dumps({
    "rebuilt": [{"name": u["name"], "host": u["host"], "types": u["types"]} for u in order],
    "kept": [u["name"] for u in kept], "mod": mod["name"],
    "mod_call": mod["call"]}, indent=1))

def size(paths):
    return sum(Path(p).stat().st_size for p in paths if Path(p).is_file())
kept_bytes = size(p for u in kept for p in u["outputs"])
kept_meta = size(p for u in kept for p in u["outputs"] if not p.endswith(".so"))
total = sum(f.stat().st_size for f in root.rglob("*") if f.is_file())
rebuilt_ci = size(ci_outputs)
with (out / "sizes.txt").open("w") as f:
    f.write(f"bundle root (everything): {total/1e6:.1f} MB\n")
    f.write(f"CI outputs kept (std + crates under no macro): {kept_bytes/1e6:.1f} MB (rlib/rmeta {kept_meta/1e6:.1f} MB)\n")
    f.write(f"CI outputs of the rebuilt crates (naive test only): {rebuilt_ci/1e6:.1f} MB\n")
    f.write(f"sources + build-script outputs: {(total - kept_bytes - rebuilt_ci)/1e6:.1f} MB (approx.)\n")
print((out / "sizes.txt").read_text())
