#!/usr/bin/env bash
# Builds the static multi-app Stebe storyboard demo bundle (Apple Reminders, Flighty, Point-Free SyncUps)
# ready to serve locally or deploy to S3/CloudFront (e.g. stebe-demo.jjpcodes.com).
#
# Usage: scripts/build_demo_site.sh <outDir> [remindersBuildDir] [flightyBuildDir] [syncupsBuildDir]

set -euo pipefail

if [[ $# -lt 1 ]]; then
    echo "Usage: $0 <outDir> [remindersDir] [flightyDir] [syncupsDir]" >&2
    exit 2
fi

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR="$1"
REM_DIR="${2:-}"
FLT_DIR="${3:-}"
SYN_DIR="${4:-}"

STEBE_BIN="${STEBE_BIN:-}"
if [[ -z "$STEBE_BIN" ]]; then
    STEBE_BIN="$(mktemp -d "${TMPDIR:-/tmp}/stebe-demo-bin.XXXXXX")/stebe"
    (cd "$REPO_ROOT" && go build -o "$STEBE_BIN" ./cmd/stebe)
fi

WORK_TMP=""
if [[ -z "$REM_DIR" || -z "$FLT_DIR" || -z "$SYN_DIR" ]]; then
    WORK_TMP="$(mktemp -d "${TMPDIR:-/tmp}/stebe-demo-builds.XXXXXX")"
    trap '[[ -n "$WORK_TMP" && -d "$WORK_TMP" ]] && rm -r "$WORK_TMP"' EXIT
fi

if [[ -z "$REM_DIR" ]]; then
    REM_DIR="$WORK_TMP/reminders"
    STEBE_STORYBOARD_APPEARANCES=light,dark "$STEBE_BIN" build "$REPO_ROOT/lang/examples/apple_reminders" --out "$REM_DIR"
fi
if [[ -z "$FLT_DIR" ]]; then
    FLT_DIR="$WORK_TMP/flighty"
    STEBE_STORYBOARD_APPEARANCES=dark "$STEBE_BIN" build "$REPO_ROOT/lang/examples/flighty" --out "$FLT_DIR"
fi
if [[ -z "$SYN_DIR" ]]; then
    SYN_DIR="$WORK_TMP/syncups"
    STEBE_STORYBOARD_APPEARANCES=light,dark "$STEBE_BIN" build "$REPO_ROOT/lang/examples/syncups" --out "$SYN_DIR"
fi

STAGE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/stebe-demo-stage.XXXXXX")"
cp -R "$REPO_ROOT/canvas/." "$STAGE_DIR/"
cp "$REPO_ROOT/llms.txt" "$STAGE_DIR/llms.txt"

copy_app_artifacts() {
    local src="$1"
    local dst="$2"
    mkdir -p "$dst/renders"
    for f in application_screen_graph.pb application_screen_graph.json sample_data_scenarios.pb sample_data_scenarios.json layout.png layout.txt app.sig map.txt; do
        if [[ -f "$src/$f" ]]; then
            cp "$src/$f" "$dst/$f"
        fi
    done
    if [[ -d "$src/renders" ]]; then
        for f in "$src/renders"/*.png "$src/renders"/*.pb "$src/renders"/*.json; do
            if [[ -f "$f" ]]; then
                cp "$f" "$dst/renders/"
            fi
        done
    fi
}

copy_app_artifacts "$REM_DIR" "$STAGE_DIR/apps/reminders"
copy_app_artifacts "$FLT_DIR" "$STAGE_DIR/apps/flighty"
copy_app_artifacts "$SYN_DIR" "$STAGE_DIR/apps/syncups"

cat > "$STAGE_DIR/apps.json" <<'EOF'
{
  "defaultAppId": "reminders",
  "apps": [
    {
      "id": "reminders",
      "name": "Apple Reminders",
      "subtitle": "14 screens · Light & Dark · 0 SwiftUI",
      "basePath": "./apps/reminders"
    },
    {
      "id": "flighty",
      "name": "Flighty",
      "subtitle": "16 screens · 3 tabs · OLED Dark",
      "basePath": "./apps/flighty"
    },
    {
      "id": "syncups",
      "name": "SyncUps",
      "subtitle": "Point-Free OSS · 14 screens · Light & Dark",
      "basePath": "./apps/syncups"
    }
  ]
}
EOF

mkdir -p "$(dirname "$OUT_DIR")"
if [[ -d "$OUT_DIR" ]]; then
    rm -r "$OUT_DIR"
fi
mv "$STAGE_DIR" "$OUT_DIR"
echo "Built static multi-app Stebe demo site at $OUT_DIR"
