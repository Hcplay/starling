# Question 2, second part: Armor HUD against the bundle sdk_pack.py made. `naive`: the mod alone against what CI
# built (its macros are x86-64). `full`: the phone rebuilds the macros and every crate above them, then the mod.
. "$FILES/spike/device/env.sh"
export SDK=$S/sdk
mode=${1:-full}
echo "== SDK $(du -sh "$SDK" | cut -f1) mode=$mode"
# Cargo's LD_LIBRARY_PATH (the CI's target folders) would hide the compiler's own libraries: dropped here.
for t in naive full; do
  sed -e "s#@SDK@#$SDK#g" -e "s# 'LD_LIBRARY_PATH=[^']*'##g" -e "s# LD_LIBRARY_PATH=[^ ]*##g" "$SDK/replay-$t.tmpl" > "$S/replay-$t.sh"
done
[ -n "${FORCE_VERSION:-}" ] && export RUSTC_FORCE_RUSTC_VERSION="$FORCE_VERSION" && echo "[env] RUSTC_FORCE_RUSTC_VERSION=$FORCE_VERSION"
if [ "$mode" = full ]; then
  sed "s#@SDK@#$SDK#g" "$SDK/ci-outputs.txt" | while read -r f; do [ -n "$f" ] && rm -f "$f"; done
fi
df -h "$FILES" | tail -1
measure sh "$S/replay-$mode.sh"
echo "exit=$?"
df -h "$FILES" | tail -1
du -sh "$SDK"
find "$SDK/root" -name 'libarmorhud*.so' -newer "$S/replay-$mode.sh" -exec ls -la {} \;
