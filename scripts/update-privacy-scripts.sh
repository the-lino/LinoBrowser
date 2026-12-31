#!/usr/bin/env bash
set -euo pipefail

# Build and vendor official DuckDuckGo content-scope-scripts fingerprinting
# protections (Apache-2.0) into lino/Resources/WebScripts/ddg-content-scope-fingerprint.js
# so xcodebuild requires no Node.js runtime during normal macOS builds.

DDG_CSS_VERSION="26.3.0"
DDG_CSS_REPO="https://github.com/duckduckgo/content-scope-scripts.git"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PATCH_FILE="$ROOT_DIR/scripts/patches/ddg-content-scope-scripts-26.3.0.patch"
OUT_FILE="$ROOT_DIR/lino/Resources/WebScripts/ddg-content-scope-fingerprint.js"
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/lino-ddg-css.XXXXXX")"

cleanup() {
    rm -rf "$WORK_DIR"
}
trap cleanup EXIT

if [[ ! -f "$PATCH_FILE" ]]; then
    echo "Error: patch file not found at $PATCH_FILE" >&2
    exit 1
fi

if [[ -n "${DDG_CSS_SRC_DIR:-}" && -d "$DDG_CSS_SRC_DIR" ]]; then
    SRC_DIR="$DDG_CSS_SRC_DIR"
    echo "Using existing content-scope-scripts checkout at $SRC_DIR"
    pushd "$SRC_DIR" >/dev/null
    if git apply --check "$PATCH_FILE" 2>/dev/null; then
        git apply "$PATCH_FILE"
    fi
    popd >/dev/null
else
    SRC_DIR="$WORK_DIR/content-scope-scripts"
    echo "Cloning content-scope-scripts@${DDG_CSS_VERSION}..."
    git clone --depth 1 --branch "$DDG_CSS_VERSION" "$DDG_CSS_REPO" "$SRC_DIR"
    pushd "$SRC_DIR" >/dev/null
    git apply --check "$PATCH_FILE"
    git apply "$PATCH_FILE"
    npm ci --no-audit --no-fund
    popd >/dev/null
fi

ESBUILD="$SRC_DIR/node_modules/.bin/esbuild"
if [[ ! -x "$ESBUILD" ]]; then
    echo "Error: esbuild not found at $ESBUILD" >&2
    exit 1
fi

# Materialize entry + shim with resolved absolute source path
mkdir -p "$WORK_DIR/entry"
sed "s|__DDG_CSS_SRC__|$SRC_DIR|g" "$ROOT_DIR/scripts/privacy/lino-content-feature.js" > "$WORK_DIR/entry/lino-content-feature.js"
sed "s|__DDG_CSS_SRC__|$SRC_DIR|g" "$ROOT_DIR/scripts/privacy/lino-ddg-fingerprint-entry.js" > "$WORK_DIR/entry/lino-ddg-fingerprint-entry.js"
cat > "$WORK_DIR/entry/empty-features.js" <<'EOF'
export const platformSupport = {};
export const featureConfigDependencies = {};
EOF

BUILT_FILE="$WORK_DIR/ddg-content-scope-fingerprint.js"
NODE_PATH="$SRC_DIR/node_modules" node - "$SRC_DIR" "$WORK_DIR/entry/lino-ddg-fingerprint-entry.js" "$WORK_DIR/entry/lino-content-feature.js" "$WORK_DIR/entry/empty-features.js" "$BUILT_FILE" <<'NODE'
const path = require('path');
const esbuild = require('esbuild');

const [srcDir, entryFile, contentFeatureShim, emptyFeaturesShim, outFile] = process.argv.slice(2);
const injectedSrc = path.join(srcDir, 'injected', 'src');

esbuild.build({
    entryPoints: [entryFile],
    bundle: true,
    minify: true,
    format: 'iife',
    target: 'safari17',
    define: { 'import.meta.injectName': '"apple"' },
    outfile: outFile,
    nodePaths: [path.join(srcDir, 'node_modules')],
    plugins: [
        {
            name: 'lino-ddg-css-shims',
            setup(build) {
                build.onResolve({ filter: /^\.\.\/content-feature(\.js)?$/ }, () => ({
                    path: contentFeatureShim,
                }));
                build.onResolve({ filter: /^\.\/features(\.js)?$/ }, (args) => {
                    if (args.resolveDir === injectedSrc) {
                        return { path: emptyFeaturesShim };
                    }
                    return null;
                });
            },
        },
    ],
}).catch((err) => {
    console.error(err);
    process.exit(1);
});
NODE

SHA256="$(shasum -a 256 "$BUILT_FILE" | awk '{print $1}')"
mkdir -p "$(dirname "$OUT_FILE")"

{
    printf '/*\n'
    printf ' * Built from https://github.com/duckduckgo/content-scope-scripts (tag %s)\n' "$DDG_CSS_VERSION"
    printf ' * License: Apache-2.0\n'
    printf ' * Modules: fingerprinting-hardware, fingerprinting-canvas, fingerprinting-audio,\n'
    printf ' *          fingerprinting-battery, fingerprinting-temporary-storage + Lino surface profile\n'
    printf ' * Source SHA-256: %s\n' "$SHA256"
    printf ' */\n'
    cat "$BUILT_FILE"
} > "$OUT_FILE"

SIZE_KB=$(( $(wc -c < "$OUT_FILE") / 1024 ))
echo "Wrote $OUT_FILE (${SIZE_KB} KB, sha256=${SHA256})"
