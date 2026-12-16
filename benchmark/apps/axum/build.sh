#!/usr/bin/env bash
# Builds the release binary from the committed Cargo.lock into target/ and links it as bin/axum.
set -euo pipefail
cd "$(dirname "$0")"
cargo build --release --locked
mkdir -p bin
ln -f target/release/axum bin/axum 2>/dev/null || cp -f target/release/axum bin/axum
