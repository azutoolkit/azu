#!/bin/sh
# Builds the servers into bin/: all of them, or the ones named (azu http2 hyper axum actix go h2o).
#
# Needs crystal and shards, cargo, go, and for h2o cmake, a C compiler, git and the OpenSSL headers.
set -eu
cd "$(dirname "$0")"
here=$PWD
mkdir -p bin tmp
H2O_COMMIT=52a347613224200d184b8272815bc5fa8cdd5878

crystal_app() {
  (cd apps/azu && shards install && crystal build --release "src/$1.cr" -o "$here/bin/$2")
}

rust_app() {
  (cd "apps/$1" && cargo build --release --locked && cp target/release/srv "$here/bin/$1")
}

h2o_app() {
  [ -d tmp/h2o ] || git clone -q --filter=blob:none --no-checkout https://github.com/h2o/h2o.git tmp/h2o
  git -C tmp/h2o checkout -q "$H2O_COMMIT"
  mkdir -p tmp/h2o-build
  (cd tmp/h2o-build && cmake -DCMAKE_BUILD_TYPE=Release -DWITH_MRUBY=OFF -DDISABLE_LIBUV=ON ../h2o >/dev/null && make -j2 libh2o-evloop >/dev/null)
  includes=$(find tmp/h2o/deps -maxdepth 2 -name include -type d | sed 's/^/-I/')
  # shellcheck disable=SC2086
  cc -O2 -DH2O_USE_LIBUV=0 -Itmp/h2o/include $includes -Itmp/h2o/deps/klib -Itmp/h2o/deps/cloexec \
    -Itmp/h2o/deps/golombset -Itmp/h2o/deps/picotest -Itmp/h2o/deps/yoml -o bin/h2o apps/h2o/server.c \
    tmp/h2o-build/libh2o-evloop.a $(find tmp/h2o-build -maxdepth 1 -name 'lib*.a' ! -name '*h2o*') \
    -lssl -lcrypto -lz -lm -ldl -lpthread
}

[ $# -gt 0 ] || set -- azu http2 hyper axum actix go h2o
for name in "$@"; do
  echo "building $name"
  case $name in
    azu) crystal_app app azu ;;
    http2) crystal_app http2 http2 ;;
    hyper | axum | actix) rust_app "$name" ;;
    go) (cd apps/go && go build -o "$here/bin/go" .) ;;
    h2o) h2o_app ;;
    *) echo "unknown server: $name" >&2; exit 1 ;;
  esac
done
