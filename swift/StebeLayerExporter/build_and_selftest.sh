#!/usr/bin/env bash
# Builds IosCoreTextDynamicTypeInterposer.c + StebeLayerExporter + SelfTest directly
# against iPhoneOS SDK, retags to headless Mac Catalyst (zero Simulator, ~30 MB RAM),
# runs the multi-region SwiftUI self-test, verifies HTML/SVG + Protobuf JSON outputs,
# and cleans up temporary build artifacts unless --keep-artifacts is passed.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
KEEP_ARTIFACTS=0
if [[ "${1:-}" == "--keep-artifacts" ]]; then
    KEEP_ARTIFACTS=1
fi

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/stebe-layer-exporter-selftest.XXXXXX")"
OUT_DIR="$WORK_DIR/out"
APP_BUNDLE="$WORK_DIR/StebeLayerExporterHost.app"

SDK_PATH="$(xcrun --sdk iphoneos --show-sdk-path)"
IOS_SDK_VERSION="${STEBE_IOS_SDK_VERSION:-$(xcrun --sdk iphoneos --show-sdk-version)}"
TARGET_TRIPLE="arm64-apple-ios${IOS_SDK_VERSION}"

echo "==> Compiling IosCoreTextDynamicTypeInterposer.c"
xcrun --sdk iphoneos clang \
    -isysroot "$SDK_PATH" \
    -target "$TARGET_TRIPLE" \
    -dynamiclib \
    "$SCRIPT_DIR/IosCoreTextDynamicTypeInterposer.c" \
    -framework CoreText \
    -framework CoreFoundation \
    -Wl,-undefined,dynamic_lookup \
    -o "$WORK_DIR/IosDynamicTypeRaw.dylib"

"$SCRIPT_DIR/retag_ios_macho_to_catalyst.sh" \
    "$WORK_DIR/IosDynamicTypeRaw.dylib" \
    "$WORK_DIR/DynamicType.dylib"

echo "==> Compiling StebeLayerExporter + SelfTest with swiftc ($TARGET_TRIPLE)"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
cp "$SCRIPT_DIR/Info.plist" "$APP_BUNDLE/Contents/Info.plist"

xcrun --sdk iphoneos swiftc \
    -sdk "$SDK_PATH" \
    -target "$TARGET_TRIPLE" \
    -swift-version 5 \
    -parse-as-library \
    -module-name StebeLayerExporterSelfTest \
    "$REPO_ROOT/swift/StebeFramework/ApplicationContract.swift" \
    "$SCRIPT_DIR/InvisibleCatalystHost.swift" \
    "$SCRIPT_DIR/IphoneSystemColourPalette.swift" \
    "$SCRIPT_DIR/LiveLayerToHtmlFragmentExporter.swift" \
    "$SCRIPT_DIR/StebeExporterHarnessMain.swift" \
    "$SCRIPT_DIR/SelfTest/SelfTestScreenRegistry.swift" \
    -o "$WORK_DIR/StebeLayerExporterHostRaw"

"$SCRIPT_DIR/retag_ios_macho_to_catalyst.sh" \
    "$WORK_DIR/StebeLayerExporterHostRaw" \
    "$APP_BUNDLE/Contents/MacOS/StebeLayerExporterHost"

codesign -s - --force "$APP_BUNDLE" >/dev/null 2>&1

echo "==> Running headless Mac Catalyst render host (zero Simulator)"
mkdir -p "$OUT_DIR"
DYLD_INSERT_LIBRARIES="$WORK_DIR/DynamicType.dylib" \
STEBE_EXPORT_OUTPUT_DIR="$OUT_DIR" \
    "$APP_BUNDLE/Contents/MacOS/StebeLayerExporterHost"

echo "==> Verifying generated HTML/SVG fragments and Protobuf JSON boxes"
python3 - "$OUT_DIR" <<'PY'
import json
import pathlib
import sys

out_dir = pathlib.Path(sys.argv[1])
manifest = json.loads((out_dir / "render_manifest.json").read_text())
assert len(manifest) == 3, f"Expected 3 exported screens, got {len(manifest)}"

default_font_sizes = {}
xxl_font_sizes = {}

for entry in manifest:
    html_path = out_dir / entry["fragment_html_path"]
    json_path = out_dir / entry["element_boxes_json_path"]
    assert html_path.exists(), f"Missing HTML fragment: {html_path}"
    assert json_path.exists(), f"Missing element boxes JSON: {json_path}"

    html = html_path.read_text()
    assert html.startswith('<div class="stebe-screen-fragment"'), f"Fragment must start with root div: {html[:120]}"
    assert "<!doctype" not in html.lower(), "Fragment must NEVER contain <!doctype html>"
    assert "<script" not in html.lower(), "Fragment must NEVER contain <script>"
    assert "<text " in html, f"Expected real selectable <text> in {html_path.name}"
    assert "<path " in html, f"Expected vector <path> in {html_path.name}"
    assert "<linearGradient " in html, f"Expected vector <linearGradient> in {html_path.name}"
    assert 'data-stebe-node-id="' in html, f"Expected data-stebe-node-id in {html_path.name}"
    assert 'data-copy-key="WorkoutTimer.sessionTitle"' in html, f"Missing WorkoutTimer.sessionTitle in {html_path.name}"
    assert 'data-copy-key="WorkoutTimer.startHangButton"' in html, f"Missing WorkoutTimer.startHangButton in {html_path.name}"
    assert 'data-component="WorkoutTimerRing"' in html, f"Missing WorkoutTimerRing data-component in {html_path.name}"
    assert 'data-file="swift/StebeLayerExporter/SelfTest/SelfTestScreenRegistry.swift"' in html, f"Missing data-file in {html_path.name}"
    assert "00:07" in html, f"Expected timer digits 00:07 in {html_path.name}"
    assert "Max Hangs" in html, f"Expected card title text in {html_path.name}"
    assert "Start hang" in html, f"Expected button text in {html_path.name}"

    boxes = json.loads(json_path.read_text())
    expected_root_keys = {
        "screen_site_id", "state_id", "device_profile_id", "appearance",
        "dynamic_type_size", "scenario_id", "logical_width_pt", "logical_height_pt", "elements",
    }
    assert set(boxes.keys()) == expected_root_keys, f"Unexpected root keys: {set(boxes.keys())}"
    assert boxes["screen_site_id"] == "training/workout-timer"
    assert len(boxes["elements"]) >= 4, f"Too few element boxes: {len(boxes['elements'])}"

    valid_visual_origins = {
        "ELEMENT_VISUAL_ORIGIN_UNSPECIFIED",
        "ELEMENT_VISUAL_ORIGIN_NATIVE_APPLE_CONTROL",
        "ELEMENT_VISUAL_ORIGIN_DESIGN_SYSTEM_LAYOUT",
        "ELEMENT_VISUAL_ORIGIN_REUSABLE_PRODUCT_COMPONENT",
        "ELEMENT_VISUAL_ORIGIN_SCREEN_LOCAL_COMPOSITION",
        "ELEMENT_VISUAL_ORIGIN_UNAPPROVED_CUSTOM_CHROME",
    }
    valid_text_sources = {
        "ELEMENT_TEXT_SOURCE_KIND_UNSPECIFIED",
        "ELEMENT_TEXT_SOURCE_KIND_EDITABLE_COPY",
        "ELEMENT_TEXT_SOURCE_KIND_SCENARIO_DATA",
        "ELEMENT_TEXT_SOURCE_KIND_SYSTEM_LABEL",
    }
    allowed_box_keys = {
        "node_id", "parent_node_id", "frame_pt", "swift_component_name", "visual_origin",
        "text_source_kind", "copy_key", "rendered_text", "intrinsic_text_width_pt",
        "is_text_truncated", "corner_radius_pt", "font_size_pt", "is_interactive",
        "horizontal_alignment_mode", "design_token_names", "source_location",
    }

    for el in boxes["elements"]:
        unknown = set(el.keys()) - allowed_box_keys
        assert not unknown, f"Unknown RenderedElementBox fields: {unknown}"
        assert el["visual_origin"] in valid_visual_origins, f"Invalid visual_origin: {el['visual_origin']}"
        assert el["text_source_kind"] in valid_text_sources, f"Invalid text_source_kind: {el['text_source_kind']}"
        assert set(el["frame_pt"].keys()) == {"x", "y", "width", "height"}
        assert el["horizontal_alignment_mode"] in {"leading", "center", "trailing", "full_bleed"}
        if el.get("copy_key") == "WorkoutTimer.sessionTitle" and el.get("font_size_pt", 0) > 0:
            if entry["dynamic_type_size"] == "default" and entry["appearance"] == "light":
                default_font_sizes["sessionTitle"] = el["font_size_pt"]
            elif entry["dynamic_type_size"] == "accessibility_xxl":
                xxl_font_sizes["sessionTitle"] = el["font_size_pt"]

    print(
        f"  OK {entry['device_profile_id']} {entry['appearance']} {entry['dynamic_type_size']}: "
        f"{entry['html_byte_count']} bytes, {entry['vector_text_count']} <text>, "
        f"{entry['vector_path_count']} <path>, {entry['element_box_count']} boxes, "
        f"{entry['gpu_fallback_slice_count']} gpu-slices ({entry['export_duration_ms']}ms)"
    )

if "sessionTitle" in default_font_sizes and "sessionTitle" in xxl_font_sizes:
    assert xxl_font_sizes["sessionTitle"] > default_font_sizes["sessionTitle"], (
        f"Expected Dynamic Type XXL ({xxl_font_sizes['sessionTitle']}pt) > Default ({default_font_sizes['sessionTitle']}pt)"
    )
    print(f"  OK Dynamic Type scaling verified: Default={default_font_sizes['sessionTitle']}pt -> XXL={xxl_font_sizes['sessionTitle']}pt")
PY

if [[ -f "$REPO_ROOT/go.sum" ]]; then
    echo "==> Verifying Protobuf JSON compatibility with Go protojson.Unmarshal (stebev1.RenderedScreenElementBoxes)"
    cat > "$WORK_DIR/verify_protojson.go" <<'GOEOF'
package main

import (
	"fmt"
	"os"
	"path/filepath"

	stebev1 "github.com/joshp123/stebe/gen/go/stebev1"
	"google.golang.org/protobuf/encoding/protojson"
)

func main() {
	outDir := os.Args[1]
	matches, err := filepath.Glob(filepath.Join(outDir, "*.element_boxes.json"))
	if err != nil || len(matches) == 0 {
		fmt.Fprintf(os.Stderr, "no element_boxes.json files found in %s\n", outDir)
		os.Exit(1)
	}
	unmarshaler := protojson.UnmarshalOptions{DiscardUnknown: false}
	for _, p := range matches {
		raw, err := os.ReadFile(p)
		if err != nil {
			fmt.Fprintf(os.Stderr, "read %s: %v\n", p, err)
			os.Exit(1)
		}
		var msg stebev1.RenderedScreenElementBoxes
		if err := unmarshaler.Unmarshal(raw, &msg); err != nil {
			fmt.Fprintf(os.Stderr, "protojson unmarshal %s failed: %v\n", p, err)
			os.Exit(1)
		}
		if len(msg.Elements) == 0 {
			fmt.Fprintf(os.Stderr, "protojson %s had 0 elements\n", p)
			os.Exit(1)
		}
		fmt.Printf("  OK protojson %s (%d elements, %gx%gpt)\n", filepath.Base(p), len(msg.Elements), msg.LogicalWidthPt, msg.LogicalHeightPt)
	}
}
GOEOF
    (cd "$REPO_ROOT" && go run "$WORK_DIR/verify_protojson.go" "$OUT_DIR")
else
    echo "==> Skipping live Go protojson check (go.sum not present yet; schema validated strictly in Python)"
fi

if [[ "$KEEP_ARTIFACTS" -eq 1 ]]; then
    echo "==> Artifacts kept at: $WORK_DIR"
elif [[ -d "$WORK_DIR" ]]; then
    rm -r "$WORK_DIR"
fi
echo "==> StebeLayerExporter self-test PASSED!"
