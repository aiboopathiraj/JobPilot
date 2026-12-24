#!/usr/bin/env bash
# Compiles and runs the Core test suite with a small built-in XCTest-free runner,
# since the Command Line Tools installation on this Mac does not include XCTest.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_ROOT="$ROOT/frontend/macos-app"
BUILD_DIR="$ROOT/.build"
ARCH="$(uname -m)"
TARGET="$ARCH-apple-macos12.0"

if ! SDK="$(xcrun --sdk macosx --show-sdk-path 2>/dev/null)"; then
    echo "error: macOS SDK not found. Install the Xcode Command Line Tools first." >&2
    exit 1
fi
SWIFTC="$(xcrun --find swiftc 2>/dev/null || command -v swiftc)"

TEST_SOURCES=()
while IFS= read -r file; do
    TEST_SOURCES+=("$file")
done < <(find "$APP_ROOT/Sources/Core" "$APP_ROOT/Tests" -name '*.swift' -type f | sort)

if [[ ${#TEST_SOURCES[@]} -eq 0 ]]; then
    echo "error: no test sources found." >&2
    exit 1
fi

mkdir -p "$BUILD_DIR"
TEST_BINARY="$BUILD_DIR/JobPilotTests"

echo "==> Compiling Core tests ($ARCH, macOS 12+ target)"
"$SWIFTC" \
    -parse-as-library \
    -target "$TARGET" \
    -sdk "$SDK" \
    -lsqlite3 \
    -framework PDFKit \
    -o "$TEST_BINARY" \
    "${TEST_SOURCES[@]}"

echo "==> Running tests"
"$TEST_BINARY"
