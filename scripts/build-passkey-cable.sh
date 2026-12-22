#!/usr/bin/env bash
set -euo pipefail

# build-passkey-cable.sh — Build universal (arm64 + x86_64) macOS static library liblino_cable.a
# wrapping webauthn-authenticator-rs (caBLE v2 / Hybrid Passkey transport).

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
CRATE_DIR="$ROOT_DIR/rust/lino-cable"
OUT_DIR="$ROOT_DIR/lino/Resources/lib"
OUT_LIB="$OUT_DIR/liblino_cable.a"
TARGETS=(aarch64-apple-darwin x86_64-apple-darwin)

command -v cargo >/dev/null 2>&1 || {
    echo "error: cargo is required to build liblino_cable.a" >&2
    exit 1
}

echo "Building liblino_cable.a (${TARGETS[*]}, release)..."
(
    cd "$CRATE_DIR"
    cargo test --offline
    for target in "${TARGETS[@]}"; do
        RUSTFLAGS="-C embed-bitcode=no" cargo build --release --offline --target "$target"
    done
)

mkdir -p "$OUT_DIR"
lipo -create \
    "$CRATE_DIR/target/aarch64-apple-darwin/release/liblino_cable.a" \
    "$CRATE_DIR/target/x86_64-apple-darwin/release/liblino_cable.a" \
    -output "$OUT_LIB"
strip -S "$OUT_LIB" || true
lipo -info "$OUT_LIB"
echo "Installed $OUT_LIB ($(du -h "$OUT_LIB" | cut -f1))"
