#!/usr/bin/env python3
"""RUSTC_WRAPPER: writes each rustc call (its folder, the variables cargo added, its arguments) to $SPIKE_LOG as one
JSON line, then becomes rustc. The base environment it diffs against is $SPIKE_BASE_ENV (a JSON file)."""
import json
import os
import sys

rustc, args = sys.argv[1], sys.argv[2:]
if "--crate-name" in args and os.environ.get("SPIKE_LOG"):
    try:
        with open(os.environ["SPIKE_BASE_ENV"], encoding="utf-8") as f:
            base = json.load(f)
    except OSError:
        base = {}
    added = {k: v for k, v in os.environ.items()
             if base.get(k) != v and not k.startswith(("SPIKE_", "GITHUB_", "RUNNER_", "INPUT_"))}
    with open(os.environ["SPIKE_LOG"], "a", encoding="utf-8") as f:
        f.write(json.dumps({"cwd": os.getcwd(), "rustc": rustc, "env": added, "args": args}) + "\n")
os.execvp(rustc, [rustc, *args])
