#!/usr/bin/env bash
# Builds (unless --no-build is passed) and launches JobPilot.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="$ROOT/dist/JobPilot.app"

if [[ "${1:-}" == "--no-build" ]]; then
    shift
else
    "$ROOT/scripts/build.sh"
fi

if [[ ! -d "$APP" ]]; then
    echo "error: $APP does not exist. Run ./scripts/build.sh first." >&2
    exit 1
fi

# Stop an older local build so the new bundle is the one that opens.
pkill -f "$APP/Contents/MacOS/JobPilot" >/dev/null 2>&1 || true
sleep 0.3

# Point the app at the project .env at runtime. This lets provider keys in
# .env work without ever copying them into JobPilot.app, and means edits to
# .env apply without rebuilding (when launched through this script).
OPEN_ARGS=(-na "$APP")
if [[ -f "$ROOT/.env" ]]; then
    OPEN_ARGS+=(--env "JOBPILOT_ENV_FILE=$ROOT/.env")
fi
# Project root lets the app find skills/ and an optional mcp.json. Only the
# path is passed; mcp.json stays outside the bundle so tokens are not copied.
OPEN_ARGS+=(--env "JOBPILOT_PROJECT_ROOT=$ROOT")
if [[ -f "$ROOT/mcp.json" ]]; then
    OPEN_ARGS+=(--env "JOBPILOT_MCP_CONFIG=$ROOT/mcp.json")
fi
if [[ -d "$ROOT/skills" ]]; then
    OPEN_ARGS+=(--env "JOBPILOT_SKILLS_DIR=$ROOT/skills")
fi
if [[ $# -gt 0 ]]; then
    OPEN_ARGS+=(--args "$@")
fi
open "${OPEN_ARGS[@]}"
echo "==> Opened JobPilot"
