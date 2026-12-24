#!/usr/bin/env bash
# Builds (cached by source hash) and runs the SwiftSyntax AST analyzer and compile-time instrumenter.

set -euo pipefail

if [[ $# -lt 1 ]]; then
    echo "Usage: $0 <appDir> [--out <report.json>]" >&2
    exit 2
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC_FILE="$SCRIPT_DIR/main.swift"
DEV_DIR="$(xcode-select -p 2>/dev/null || echo "/Applications/Xcode.app/Contents/Developer")"
TOOLCHAIN="$DEV_DIR/Toolchains/XcodeDefault.xctoolchain"
HOST_LIB="$TOOLCHAIN/usr/lib/swift/host"

SRC_HASH="$(shasum -a 256 "$SRC_FILE" | awk '{print substr($1,1,16)}')"
CACHE_DIR="${TMPDIR:-/tmp}/stebe-swift-syntax-analyzer"
BIN_PATH="$CACHE_DIR/swift-syntax-analyzer-$SRC_HASH"

if [[ ! -x "$BIN_PATH" ]]; then
    mkdir -p "$CACHE_DIR"
    TMP_BIN="$BIN_PATH.tmp.$$"
    xcrun swiftc -O -parse-as-library "$SRC_FILE" \
        -I "$HOST_LIB" \
        -L "$HOST_LIB" \
        -lSwiftSyntax \
        -lSwiftParser \
        -Xlinker -rpath -Xlinker "$HOST_LIB" \
        -o "$TMP_BIN"
    mv "$TMP_BIN" "$BIN_PATH"
fi

exec "$BIN_PATH" "$@"
