# Question 1: can this app execute the toolchain, and from where.
. "$FILES/spike/device/env.sh"
echo "== T1 executables in this APK's native library folder ($TOOLS)"
ls -la "$TOOLS" | head -40
du -sh "$TOOLS"
measure "$TOOLS/libexe_rustc.so" -vV
"$TOOLS/libexe_lld.so" -flavor gnu --version
"$BIN/ld.lld" --version
"$BIN/clang" --version | head -2
echo "== T3 the same rustc copied into the app's files (plain exec)"
mkdir -p "$S/x" && cp "$TOOLS/libexe_rustc.so" "$S/x/rustc" && chmod 700 "$S/x/rustc"
ls -laZ "$S/x/rustc"
"$S/x/rustc" -vV; echo "T3 exit=$?"
echo "== T4 the copy through /system/bin/linker64"
/system/bin/linker64 "$S/x/rustc" -vV; echo "T4 exit=$?"
echo "== T5 libraries from the app's files, executable from the APK"
mkdir -p "$S/libs" && for f in "$TOOLS"/*.so; do case $f in *libexe_*) ;; *) cp "$f" "$S/libs/";; esac; done
du -sh "$S/libs"
sleep 20 | LD_LIBRARY_PATH="$S/libs" "$TOOLS/libexe_rustc.so" - --crate-type lib --emit metadata -o "$S/out/stdin.rmeta" &
pid=$!
sleep 3
echo "maps of $pid:"; grep -E "librustc_driver|libLLVM|libstd" "/proc/$pid/maps" | awk '{print $6}' | sort -u
wait $pid; echo "T5 exit=$?"
echo "== T6 everything from the app's files: linker64 + LD_LIBRARY_PATH"
LD_LIBRARY_PATH="$S/libs" /system/bin/linker64 "$S/x/rustc" -vV; echo "T6 exit=$?"
rm -rf "$S/x" "$S/libs"
echo "== SELinux: $(cat /proc/self/attr/current)"
