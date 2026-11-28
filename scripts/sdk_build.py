#!/usr/bin/env python3
"""Builds one native mod the way the Starling checkout's tools/android_native_sdk.py `mods` does (same staging, flags,
std and profile), but without the game itself (sunrise-android): only the mod and the API closure it reads. Every
rustc call is logged (rustc_log.py), so sdk_pack.py can replay the build somewhere else.

    sdk_build.py GAME_CHECKOUT MOD.smod OUT PROFILE
"""
import json
import os
import sys
from pathlib import Path

game, smod, out, profile = Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve(), Path(sys.argv[3]).resolve(), sys.argv[4]
here = Path(__file__).resolve().parent
os.chdir(game)
sys.path.insert(0, str(game / "tools"))
sys.path.insert(0, str(game / "packaging" / "android"))
os.environ["RUSTFLAGS"] = "-C prefer-dynamic"
import android_native_sdk as sdk  # noqa: E402
import build_apk  # noqa: E402

sdk.prepare()
original = build_apk.build_library


def only_mods(profile, ndk, sdkdir, abi=build_apk.ABI, packages=(), **kwargs):
    packages = tuple(p for p in packages if p != "sunrise-android")
    print(f"spike: building {packages} without the game", flush=True)
    return original(profile, ndk, sdkdir, abi, packages, **kwargs)


build_apk.build_library = only_mods
out.parent.mkdir(parents=True, exist_ok=True)
log = out.parent / "rustc-calls.jsonl"
log.unlink(missing_ok=True)
base = out.parent / "base-env.json"
base.write_text(json.dumps(dict(os.environ)))
os.environ.update(SPIKE_LOG=str(log), SPIKE_BASE_ENV=str(base), RUSTC_WRAPPER=str(here / "rustc_log.py"))
sdk.mods(out, [smod], profile, "arm64-v8a")
print(f"spike: {sum(1 for _ in log.open())} rustc calls in {log}")
