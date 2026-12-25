#!/bin/bash
set -euo pipefail

# build-sing-box.sh — Build a minimal arm64 macOS sing-box binary for Lino Browser.
#
# Built-in proxy protocols in Lino require `with_quic` (Hysteria2/QUIC),
# `with_utls` (VLESS/Reality/Trojan uTLS fingerprinting), and `with_clash_api`
# (native Clash /proxies/{tag}/delay latency testing without spawning per-node processes).
# Dropping the other unused tags (gVisor, WireGuard, Tailscale, OpenVPN, etc.) and
# building arm64-only with CGO_ENABLED=0 keeps the bundled binary slim.
#
# To re-enable additional protocols for customSingBoxJSON (e.g. WireGuard), override:
#   SING_BOX_TAGS="with_quic,with_utls,with_clash_api,with_wireguard" ./scripts/build-sing-box.sh

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

SING_BOX_VERSION="${SING_BOX_VERSION:-1.14.7}"
SING_BOX_REF="${SING_BOX_REF:-v${SING_BOX_VERSION}}"
SING_BOX_TAGS="${SING_BOX_TAGS:-with_quic,with_utls,with_clash_api}"
TARGET_ARCH="${TARGET_ARCH:-arm64}"
case "$TARGET_ARCH" in
    arm64)  GO_ARCH="arm64" ;;
    x86_64) GO_ARCH="amd64" ;;
    *)      echo "Error: Unsupported TARGET_ARCH '${TARGET_ARCH}' (expected arm64 or x86_64)." >&2; exit 1 ;;
esac
OUT_BIN="${OUT_BIN:-$ROOT_DIR/lino/Resources/bin/sing-box}"

if ! command -v go >/dev/null 2>&1; then
    echo "Error: Go toolchain not found in PATH." >&2
    exit 1
fi

TMP_DIR="$(mktemp -d /tmp/lino-sing-box.XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT

echo "Cloning sagernet/sing-box (${SING_BOX_REF})..."
git clone --depth 1 --branch "${SING_BOX_REF}" https://github.com/SagerNet/sing-box.git "$TMP_DIR/src"

mkdir -p "$(dirname "$OUT_BIN")"
TMP_OUT="$TMP_DIR/sing-box-${TARGET_ARCH}"

echo "Building slim ${TARGET_ARCH} sing-box v${SING_BOX_VERSION} (tags: ${SING_BOX_TAGS})..."
(
    cd "$TMP_DIR/src"
    CGO_ENABLED=0 GOOS=darwin GOARCH="${GO_ARCH}" \
        go build -trimpath \
        -tags "${SING_BOX_TAGS}" \
        -ldflags="-s -w -buildid= -X github.com/sagernet/sing-box/constant.Version=${SING_BOX_VERSION}" \
        -o "$TMP_OUT" \
        ./cmd/sing-box
)

chmod +x "$TMP_OUT"
file "$TMP_OUT"
if [[ "$(uname -m)" == "$TARGET_ARCH" ]]; then
    "$TMP_OUT" version
fi
mv -f "$TMP_OUT" "$OUT_BIN"
echo "Installed slim ${TARGET_ARCH} sing-box to ${OUT_BIN} ($(du -h "$OUT_BIN" | cut -f1))"
