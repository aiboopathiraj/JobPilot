#!/usr/bin/env bash
# Builds a self-contained local development .app bundle with swiftc.
# No Xcode project or third-party packages are required.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_ROOT="$ROOT/frontend/macos-app"
BUILD_DIR="$ROOT/.build"
DIST_DIR="$ROOT/dist"
APP="$DIST_DIR/JobPilot.app"
ARCH="$(uname -m)"
TARGET="$ARCH-apple-macos12.0"

if ! SDK="$(xcrun --sdk macosx --show-sdk-path 2>/dev/null)"; then
    echo "error: macOS SDK not found. Install the Xcode Command Line Tools first." >&2
    exit 1
fi

SWIFTC="$(xcrun --find swiftc 2>/dev/null || command -v swiftc)"
if [[ -z "$SWIFTC" ]]; then
    echo "error: swiftc not found. Install the Xcode Command Line Tools first." >&2
    exit 1
fi

APP_SOURCES=()
while IFS= read -r file; do
    APP_SOURCES+=("$file")
done < <(find "$APP_ROOT/Sources/Core" "$APP_ROOT/Sources/App" -name '*.swift' -type f | sort)

if [[ ${#APP_SOURCES[@]} -eq 0 ]]; then
    echo "error: no Swift sources found under $APP_ROOT/Sources" >&2
    exit 1
fi

mkdir -p "$BUILD_DIR" "$DIST_DIR"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "==> Compiling JobPilot ($ARCH, macOS 12+ target)"
"$SWIFTC" \
    -parse-as-library \
    -O \
    -target "$TARGET" \
    -sdk "$SDK" \
    -lsqlite3 \
    -framework PDFKit \
    -o "$APP/Contents/MacOS/JobPilot" \
    "${APP_SOURCES[@]}"

cp "$APP_ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# App icon (Dock / Finder) plus the PNG used for in-app brand marks.
if [[ -f "$APP_ROOT/Resources/AppIcon.icns" ]]; then
    cp "$APP_ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
fi
if [[ -f "$APP_ROOT/Resources/AppIcon.png" ]]; then
    cp "$APP_ROOT/Resources/AppIcon.png" "$APP/Contents/Resources/AppIcon.png"
fi

# Bundle the skill playbooks (plain Markdown instructions, no secrets) so the
# app still has its job-search skill when launched from Finder without run.sh.
rm -rf "$APP/Contents/Resources/skills"
if [[ -d "$ROOT/skills" ]]; then
    cp -R "$ROOT/skills" "$APP/Contents/Resources/skills"
fi

# Bundle only non-secret Swift-side keys from .env. Provider API keys and the
# submit token (JOBPILOT_SUBMIT_TOKEN) are never copied into the app;
# scripts/run.sh supplies the .env path at runtime instead, and saved provider
# keys live in the macOS Keychain. mcp.json is never bundled because it may
# hold headers or tokens.
rm -f "$APP/Contents/Resources/JobPilot.env"
if [[ -f "$ROOT/.env" ]]; then
    grep -E '^[[:space:]]*(export[[:space:]]+)?JOBPILOT_(MODE|BACKEND_URL|WS_URL|MOCK_CHUNK_DELAY_MS|DATA_DIR|LLM_PROVIDER|LLM_MODEL|LLM_BASE_URL|TOOLS_ENABLED|RESUME_PATH|MCP_CONFIG|SKILLS_DIR)[[:space:]]*=' \
        "$ROOT/.env" | grep -Ev '^[[:space:]]*(export[[:space:]]+)?JOBPILOT_(SUBMIT_TOKEN|LLM_API_KEY)[[:space:]]*=' \
        > "$APP/Contents/Resources/JobPilot.env" || true
    if [[ ! -s "$APP/Contents/Resources/JobPilot.env" ]]; then
        rm -f "$APP/Contents/Resources/JobPilot.env"
    elif grep -Eq '^[[:space:]]*(export[[:space:]]+)?[A-Za-z0-9_]*(KEY|SECRET|TOKEN)[[:space:]]*=' "$APP/Contents/Resources/JobPilot.env"; then
        echo "error: refusing to bundle what looks like a secret into JobPilot.env" >&2
        exit 1
    fi
fi

if command -v codesign >/dev/null 2>&1; then
    codesign --force --sign - "$APP" >/dev/null 2>&1 || \
        echo "warning: ad-hoc codesign failed; the app can still be launched locally."
fi

if [[ -f "$APP/Contents/Resources/JobPilot.env" ]]; then
    echo "==> Included non-secret Swift-side configuration from .env (API keys stay out of the bundle)"
else
    echo "==> No .env found (using built-in defaults; copy .env.example to .env to customize)"
fi
echo "==> Built $APP"
