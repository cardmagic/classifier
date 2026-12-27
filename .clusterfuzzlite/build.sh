#!/bin/bash -eu

# Build ClusterFuzzLite targets for classifier's C extensions.
# Stemmers are standalone C. Matrix, vector, and SVD entry points go through
# the Ruby C API, so that target embeds Ruby and ships the needed libraries.

cd "$SRC/classifier"

STEMMER_DIR="$SRC/classifier/ext/classifier_stemmer"
LINALG_DIR="$SRC/classifier/ext/classifier"
FUZZ_DIR="$SRC/classifier/.clusterfuzzlite"

$CC $CFLAGS -I"$STEMMER_DIR" -c "$STEMMER_DIR/porter.c" -o "$WORK/porter.o"
$CC $CFLAGS -I"$STEMMER_DIR" -c "$STEMMER_DIR/porter2.c" -o "$WORK/porter2.o"
$CC $CFLAGS -I"$STEMMER_DIR" -c "$FUZZ_DIR/stemmer_fuzzer.c" -o "$WORK/stemmer_fuzzer.o"
$CXX $CXXFLAGS "$WORK/stemmer_fuzzer.o" "$WORK/porter.o" "$WORK/porter2.o" \
  -o "$OUT/stemmer_fuzzer" $LIB_FUZZING_ENGINE

RUBY_HDR="$(ruby -rrbconfig -e 'print RbConfig::CONFIG["rubyhdrdir"]')"
RUBY_ARCHHDR="$(ruby -rrbconfig -e 'print RbConfig::CONFIG["rubyarchhdrdir"]')"
RUBY_LIB="$(ruby -rrbconfig -e 'print RbConfig::CONFIG["libdir"]')"

$CC $CFLAGS -fPIC -I"$LINALG_DIR" -I"$RUBY_HDR" -I"$RUBY_ARCHHDR" \
  -c "$FUZZ_DIR/linalg_fuzzer.c" -o "$WORK/linalg_fuzzer.o"

for src in classifier_ext.c vector.c matrix.c svd.c incremental_svd.c eigen.c logistic.c; do
  $CC $CFLAGS -fPIC -I"$LINALG_DIR" -I"$RUBY_HDR" -I"$RUBY_ARCHHDR" \
    -c "$LINALG_DIR/$src" -o "$WORK/${src%.c}.o"
done

RUBY_LINK=(-lm)
RUBY_LIB_FILE=""
for dir in \
  "$RUBY_LIB" \
  "$(ruby -rrbconfig -e 'print RbConfig::CONFIG["archlibdir"]')" \
  /usr/lib /usr/lib64 /usr/lib/x86_64-linux-gnu /lib/x86_64-linux-gnu; do
  [ -n "$dir" ] || continue
  for candidate in "$dir"/libruby.so "$dir"/libruby.so.* "$dir"/libruby-*.so "$dir"/libruby-*.so.*; do
    if [ -e "$candidate" ]; then
      RUBY_LIB_FILE="$candidate"
      break 2
    fi
  done
done

if [ -n "$RUBY_LIB_FILE" ]; then
  # Ubuntu names the shared library libruby-X.Y.so, so link the file itself.
  RUBY_LINK+=("$RUBY_LIB_FILE" -Wl,-rpath,'$ORIGIN')
elif [ -f "$RUBY_LIB/libruby-static.a" ]; then
  RUBY_LINK+=("$RUBY_LIB/libruby-static.a" -lz -lrt -lgmp -ldl -lcrypt -lpthread)
else
  echo "Could not find a Ruby library to link the linear algebra fuzzer" >&2
  ruby -rrbconfig -e 'pp RbConfig::CONFIG.slice("libdir","archlibdir","LIBRUBY_SO","LIBRUBYARG_SHARED")' >&2 || true
  exit 1
fi

$CXX $CXXFLAGS "$WORK/linalg_fuzzer.o" \
  "$WORK/classifier_ext.o" "$WORK/vector.o" "$WORK/matrix.o" "$WORK/svd.o" \
  "$WORK/incremental_svd.o" "$WORK/eigen.o" "$WORK/logistic.o" \
  "${RUBY_LINK[@]}" -o "$OUT/linalg_fuzzer" $LIB_FUZZING_ENGINE

# Copy shared libraries the run image will not have, except the C library.
copy_libs() {
  local binary="$1"
  ldd "$binary" | awk '/=> \// { print $3 }' | while read -r lib; do
    case "$lib" in
      */libc.so*|*/libm.so*|*/libdl.so*|*/libpthread.so*|*/librt.so*|*/ld-linux*.so*|*/libgcc_s.so*|*/libstdc++.so*)
        ;;
      *)
        dest="$OUT/$(basename "$lib")"
        if [ "$lib" != "$dest" ] && [ ! -e "$dest" ]; then
          cp -L "$lib" "$dest"
        fi
        ;;
    esac
  done
}

copy_libs "$OUT/linalg_fuzzer"
for lib in "$OUT"/*.so*; do
  [ -e "$lib" ] || continue
  patchelf --set-rpath '$ORIGIN' "$lib" || true
  copy_libs "$lib"
done

# Ruby keeps VM allocations until process shutdown. Disable leak reports for
# this target so ClusterFuzzLite still treats sanitizer crashes as failures.
cat > "$OUT/linalg_fuzzer.options" <<'EOF'
[asan]
detect_leaks=0
EOF
