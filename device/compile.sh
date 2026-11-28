# Question 2, first part: small crates, built and linked on the phone.
. "$FILES/spike/device/env.sh"
cd "$S"
E="--sysroot $SYSROOT --edition 2024"
echo "== C1 hello as a dylib, std inside, opt-level 2"
measure "$RUSTC" $E --crate-type dylib --crate-name hello -C opt-level=2 $LINK tests/hello/lib.rs -o out/libhello.so
ls -la out/libhello.so
echo "== C1b the same, debug (opt-level 0)"
measure "$RUSTC" $E --crate-type dylib --crate-name hello -C opt-level=0 $LINK tests/hello/lib.rs -o out/libhello_debug.so
echo "== C1c the same against the std dylib (-C prefer-dynamic)"
measure "$RUSTC" $E --crate-type dylib --crate-name hello -C opt-level=2 -C prefer-dynamic $LINK tests/hello/lib.rs -o out/libhello_dyn.so
ls -la out/libhello*.so
echo "== C2 a proc macro built here, then dlopened by rustc from the app's files"
measure "$RUSTC" $E --crate-type proc-macro --crate-name pm --extern proc_macro $LINK tests/pm/src/lib.rs -o out/libpm.so
measure "$RUSTC" $E --crate-type dylib --crate-name usepm -C opt-level=2 --extern pm=out/libpm.so $LINK tests/usepm/lib.rs -o out/libusepm.so
ls -la out/
du -sh "$S/sysroot" "$S/res" "$S/ndk"
