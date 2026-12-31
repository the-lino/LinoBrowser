#!/usr/bin/env bash
set -euo pipefail

# Build and vendor the upstream DuckDuckGo Autofill WebKit bundle (Apache-2.0)
# with Lino's clean source patch (scripts/patches/duckduckgo-autofill-19.4.0.patch)
# into lino/Resources/WebScripts/duckduckgo-autofill.js so xcodebuild requires
# no Node.js runtime during normal macOS builds.

DDG_AUTOFILL_VERSION="19.4.0"
DDG_AUTOFILL_REPO="https://github.com/duckduckgo/duckduckgo-autofill.git"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PATCH_FILE="$ROOT_DIR/scripts/patches/duckduckgo-autofill-19.4.0.patch"
OUT_FILE="$ROOT_DIR/lino/Resources/WebScripts/duckduckgo-autofill.js"
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/lino-ddg-autofill.XXXXXX")"

cleanup() {
    rm -rf "$WORK_DIR"
}
trap cleanup EXIT

if [[ ! -f "$PATCH_FILE" ]]; then
    echo "Error: patch file not found at $PATCH_FILE" >&2
    exit 1
fi

if [[ -n "${DDG_AUTOFILL_SRC_DIR:-}" && -d "$DDG_AUTOFILL_SRC_DIR" ]]; then
    echo "Building from existing duckduckgo-autofill checkout at $DDG_AUTOFILL_SRC_DIR..."
    BUILD_DIR="$DDG_AUTOFILL_SRC_DIR"
    pushd "$BUILD_DIR" >/dev/null
    # Ensure patch applies cleanly against upstream base (skip if already applied in caller checkout)
    if git apply --check "$PATCH_FILE" 2>/dev/null; then
        git apply "$PATCH_FILE"
    fi
    npm run build
    popd >/dev/null
else
    BUILD_DIR="$WORK_DIR/autofill"
    echo "Cloning duckduckgo-autofill@${DDG_AUTOFILL_VERSION}..."
    git clone --depth 1 --branch "$DDG_AUTOFILL_VERSION" "$DDG_AUTOFILL_REPO" "$BUILD_DIR"
    pushd "$BUILD_DIR" >/dev/null
    git apply --check "$PATCH_FILE"
    git apply "$PATCH_FILE"
    echo "Installing dependencies and building dist/autofill.js..."
    npm ci --no-audit --no-fund
    npm run build
    popd >/dev/null
fi

BUILT_FILE="$BUILD_DIR/dist/autofill.js"
if [[ ! -f "$BUILT_FILE" ]]; then
    echo "Error: expected build output not found at $BUILT_FILE" >&2
    exit 1
fi

SHA256="$(shasum -a 256 "$BUILT_FILE" | awk '{print $1}')"
mkdir -p "$(dirname "$OUT_FILE")"

{
    printf '/*\n'
    printf ' * Built from https://github.com/duckduckgo/duckduckgo-autofill (tag %s)\n' "$DDG_AUTOFILL_VERSION"
    printf ' * Patched from source via scripts/patches/duckduckgo-autofill-19.4.0.patch\n'
    printf ' * License: Apache-2.0\n'
    printf ' * Source SHA-256: %s\n' "$SHA256"
    printf ' */\n'
    cat "$BUILT_FILE"
} > "$OUT_FILE"

SIZE_KB=$(( $(wc -c < "$OUT_FILE") / 1024 ))
echo "Wrote $OUT_FILE (${SIZE_KB} KB, sha256=${SHA256})"
