# Question 2, second part: Armor HUD against the bundle sdk_pack.py made. `naive`: the mod alone against what CI
# built (its macros are x86-64). `full`: the phone rebuilds the macros and every crate above them, then the mod.
. "$FILES/spike/device/env.sh"
export SDK=$S/sdk
# sdk: the API closure (std, macros, mod_api...) once per game build; mod: Armor HUD against it.
mode=${1:-sdk}
echo "== SDK $(du -sh "$SDK" | cut -f1) mode=$mode"
# Cargo's LD_LIBRARY_PATH (the CI's target folders) would hide the compiler's own libraries: dropped here.
# /proc/uptime is closed to apps: mksh's EPOCHREALTIME instead.
sed -e "s#@SDK@#$SDK#g" -e "s# 'LD_LIBRARY_PATH=[^']*'##g" -e "s# LD_LIBRARY_PATH=[^ ]*##g"     -e 's#$(cut -d" " -f1 /proc/uptime)#$EPOCHREALTIME#g' "$SDK/replay-$mode.tmpl" > "$S/replay-$mode.sh"
# Build scripts wrote the CI's absolute paths into the Rust they generated (#[path], include!): moved to the bundle.
find "$SDK/root" -path '*/build/*/out/*' -name '*.rs' -exec grep -l '"/home/runner/' {} + 2>/dev/null | while read -r f; do
  sed -i "s#\"/home/runner/#\"$SDK/root/home/runner/#g" "$f"
done
# The bundle has no CI outputs, so the output folders (and the -L ones) do not exist yet.
grep -o -e '--out-dir [^ ]*' -e 'dependency=[^ ]*' "$S/replay-$mode.sh" | sed -e 's/^--out-dir //' -e 's/^dependency=//' | sort -u | while read -r d; do mkdir -p "$d"; done
[ -n "${FORCE_VERSION:-}" ] && export RUSTC_FORCE_RUSTC_VERSION="$FORCE_VERSION" && echo "[env] RUSTC_FORCE_RUSTC_VERSION=$FORCE_VERSION"
df -h "$FILES" | tail -1
measure sh "$S/replay-$mode.sh"
echo "exit=$?"
df -h "$FILES" | tail -1
du -sh "$SDK"
find "$SDK/root" -name 'libarmorhud*.so' -newer "$S/replay-$mode.sh" -exec ls -la {} \;
