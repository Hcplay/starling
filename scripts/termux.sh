#!/usr/bin/env bash
# Downloads the Termux packages the spike needs, unpacks them into root/ and reports what they hold.
set -euo pipefail
REPO=https://packages.termux.dev/apt/termux-main
OUT=$PWD/out DL=$PWD/dl ROOT=$PWD/root
mkdir -p "$OUT" "$DL" "$ROOT"
curl -fsSL "$REPO/dists/stable/main/binary-aarch64/Packages" -o "$DL/Packages"
PKGS="rust rust-std-aarch64-linux-android libllvm lld clang libcompiler-rt ndk-sysroot libc++ zlib zstd liblzma libffi libxml2 libiconv libandroid-glob ncurses libandroid-execinfo"
: > "$OUT/downloads.tsv"
for p in $PKGS; do
  f=$(awk -v p="$p" 'BEGIN{RS="";FS="\n"} {n="";f="";for(i=1;i<=NF;i++){if($i~/^Package: /)n=substr($i,10);if($i~/^Filename: /)f=substr($i,11)} if(n==p){print f;exit}}' "$DL/Packages")
  [ -n "$f" ] || { echo "no package $p"; exit 1; }
  b=$(basename "$f")
  curl -fsSL "$REPO/$f" -o "$DL/$b"
  dpkg-deb -x "$DL/$b" "$ROOT"
  printf '%s\t%s\t%s\n' "$p" "$(stat -c %s "$DL/$b")" "$b" >> "$OUT/downloads.tsv"
done
P=$ROOT/data/data/com.termux/files/usr
set +o pipefail  # the report below cuts long listings with head
echo "== downloads"; cat "$OUT/downloads.tsv"
echo "== bin"; ls -la "$P/bin" | grep -E " (rust|cargo|lld|ld\.|clang|llvm-ar)" || true
echo "== biggest files"; find "$P" -type f -printf '%s %p\n' | sort -n | tail -40 | awk '{printf "%8.1f MB %s\n", $1/1e6, $2}'
echo "== rustlib"; ls "$P/lib/rustlib"; du -sh "$P"/lib/rustlib/*/lib 2>/dev/null || true
echo "== needed"
for f in "$P/bin/rustc" "$P/bin/lld" "$(readlink -f "$P/bin/clang")" "$P"/lib/librustc_driver-*.so "$P"/lib/libLLVM*.so* "$P"/lib/libclang-cpp*.so*; do
  [ -f "$f" ] || continue
  echo "-- $f"; readelf -d "$f" | grep -E "NEEDED|RUNPATH|RPATH|SONAME" || true
done
echo "== version"; strings -n 6 "$P"/lib/librustc_driver-*.so | grep -m5 -E '^1\.100\.0' || true
echo "== ndk-sysroot"; find "$P/lib" -maxdepth 1 \( -name 'crt*' -o -name 'libc.so' -o -name 'libdl.so' -o -name 'libunwind*' -o -name 'libgcc*' \) | head
find "$P/lib/clang" -maxdepth 5 | head -20
