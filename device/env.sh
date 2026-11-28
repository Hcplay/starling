# Sourced by the device tests. NLD, OTHER_NLD, FILES and CACHE come from the runner (Run.java).
S=$FILES/spike
TOOLS=${TOOLS:-$NLD}
BIN=$S/bin
mkdir -p "$BIN" "$S/out"
ln -sf "$TOOLS/libexe_rustc.so" "$BIN/rustc"
ln -sf "$TOOLS/libexe_clang.so" "$BIN/clang"
ln -sf "$TOOLS/libexe_lld.so" "$BIN/ld.lld"
export LD_LIBRARY_PATH=${LIBS:-$TOOLS}
export RUSTC=$BIN/rustc SYSROOT=$S/sysroot
export LINK="-C linker=$BIN/clang -C link-arg=--target=aarch64-linux-android26 -C link-arg=--sysroot=$S/ndk -C link-arg=-B$BIN -C link-arg=-fuse-ld=lld -C link-arg=-resource-dir=$S/res -C link-arg=-L$S/ndk/unwind"
measure() { /system/bin/toybox time -v "$@"; }
echo "[env] cpuset=$(cat /proc/self/cpuset) cpus=$(grep Cpus_allowed_list /proc/self/status | cut -f2)"
echo "[env] tools=$TOOLS libs=$LD_LIBRARY_PATH mem: $(grep -E 'MemAvailable' /proc/meminfo)"
