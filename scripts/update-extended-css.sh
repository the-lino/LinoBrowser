#!/usr/bin/env bash
set -euo pipefail

# Build and vendor @adguard/extended-css (GPL-3.0) from upstream TypeScript source
# with Lino's clean source patch (scripts/patches/adguard-extended-css-2.3.0.patch)
# into lino/Resources/AdBlock/extended-css.min.js so xcodebuild requires no Node.js.

EXTCSS_VERSION="v2.3.0"
EXTCSS_REPO="https://github.com/AdguardTeam/ExtendedCss.git"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PATCH_FILE="$ROOT_DIR/scripts/patches/adguard-extended-css-2.3.0.patch"
OUT_FILE="$ROOT_DIR/lino/Resources/AdBlock/extended-css.min.js"
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/lino-extended-css.XXXXXX")"

cleanup() {
    rm -rf "$WORK_DIR"
}
trap cleanup EXIT

if [[ -n "${EXTCSS_SRC_DIR:-}" && -d "$EXTCSS_SRC_DIR" ]]; then
    cp -R "$EXTCSS_SRC_DIR" "$WORK_DIR/ExtendedCss"
    pushd "$WORK_DIR/ExtendedCss" >/dev/null
    git checkout -- . >/dev/null 2>&1 || true
    popd >/dev/null
else
    echo "Cloning ExtendedCss@${EXTCSS_VERSION}..."
    git clone --depth 1 --branch "$EXTCSS_VERSION" "$EXTCSS_REPO" "$WORK_DIR/ExtendedCss"
fi

if [[ ! -f "$PATCH_FILE" ]]; then
    echo "Error: patch file not found at $PATCH_FILE" >&2
    exit 1
fi

pushd "$WORK_DIR/ExtendedCss" >/dev/null
git apply --check "$PATCH_FILE"
git apply "$PATCH_FILE"
popd >/dev/null

# Resolve esbuild binary (ESBUILD_BIN override, PATH, or local npx fallback)
ESBUILD="${ESBUILD_BIN:-$(command -v esbuild || true)}"
if [[ -z "$ESBUILD" ]]; then
    echo "Installing esbuild in temporary directory..."
    pushd "$WORK_DIR" >/dev/null
    npm install --no-save --no-audit --no-fund esbuild >/dev/null
    ESBUILD="$WORK_DIR/node_modules/.bin/esbuild"
    popd >/dev/null
fi

cat > "$WORK_DIR/entry.ts" <<'EOF'
import { ExtendedCss } from './ExtendedCss/src/extended-css';
export default ExtendedCss;
EOF

BUILT_RAW="$WORK_DIR/extended-css.raw.js"
BUILT_FILE="$WORK_DIR/extended-css.min.js"
"$ESBUILD" "$WORK_DIR/entry.ts" \
    --bundle \
    --minify \
    --format=iife \
    --global-name=__linoExtCssMod \
    --target=safari17 \
    --define:process.env.EXTCSS_VERSION="\"${EXTCSS_VERSION#v}\"" \
    --outfile="$BUILT_RAW"

{
    cat "$BUILT_RAW"
    printf 'var ExtendedCss=__linoExtCssMod.default;\n'
} > "$BUILT_FILE"

SHA256="$(shasum -a 256 "$BUILT_FILE" | awk '{print $1}')"
mkdir -p "$(dirname "$OUT_FILE")"

{
    printf '/**\n'
    printf ' * @adguard/extended-css - %s (built from source with scripts/patches/adguard-extended-css-2.3.0.patch)\n' "$EXTCSS_VERSION"
    printf ' * https://github.com/AdguardTeam/ExtendedCss\n'
    printf ' * License: GPL-3.0\n'
    printf ' * Source SHA-256: %s\n' "$SHA256"
    printf ' */\n'
    cat "$BUILT_FILE"
} > "$OUT_FILE"

SIZE_KB=$(( $(wc -c < "$OUT_FILE") / 1024 ))
echo "Wrote $OUT_FILE (${SIZE_KB} KB, sha256=${SHA256})"
