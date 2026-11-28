# Question 2, second part: Armor HUD against the bundle sdk_pack.py made. `naive`: the mod alone against what CI
# built (its macros are x86-64). `full`: the phone rebuilds the macros and every crate above them, then the mod.
. "$FILES/spike/device/env.sh"
export SDK=$S/sdk
mode=${1:-full}
echo "== SDK $(du -sh "$SDK" | cut -f1) mode=$mode"
for t in naive full; do sed "s#@SDK@#$SDK#g" "$SDK/replay-$t.tmpl" > "$S/replay-$t.sh"; done
if [ "$mode" = full ]; then
  sed "s#@SDK@#$SDK#g" "$SDK/ci-outputs.txt" | while read -r f; do [ -n "$f" ] && rm -f "$f"; done
fi
df -h "$FILES" | tail -1
measure sh "$S/replay-$mode.sh"
echo "exit=$?"
df -h "$FILES" | tail -1
du -sh "$SDK"
find "$SDK/root" -name 'libarmorhud*.so' -newer "$S/replay-$mode.sh" -exec ls -la {} \;
