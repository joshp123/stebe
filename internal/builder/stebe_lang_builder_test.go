package builder_test

import (
	"image"
	"image/color"
	"image/png"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/joshp123/stebe/gen/go/stebev1"
	"github.com/joshp123/stebe/internal/builder"
	"github.com/joshp123/stebe/internal/server"
	"google.golang.org/protobuf/encoding/protowire"
	"google.golang.org/protobuf/proto"
)

func buildMinimalAppGraphPB() []byte {
	appendStr := func(b []byte, num protowire.Number, s string) []byte {
		b = protowire.AppendTag(b, num, protowire.BytesType)
		return protowire.AppendString(b, s)
	}
	appendMsg := func(b []byte, num protowire.Number, sub []byte) []byte {
		b = protowire.AppendTag(b, num, protowire.BytesType)
		return protowire.AppendBytes(b, sub)
	}

	var tr []byte
	tr = appendStr(tr, 1, "openSheet")
	tr = appendStr(tr, 2, "sheet")
	tr = appendStr(tr, 3, "home")
	tr = appendStr(tr, 4, "EditorSheet")

	var flow []byte
	flow = appendStr(flow, 1, "DemoFlow.DemoMainFlow")
	flow = appendStr(flow, 2, "DemoFlow")
	flow = appendStr(flow, 4, "home")
	flow = appendStr(flow, 5, "home")
	flow = appendMsg(flow, 6, tr)

	var world []byte
	world = appendStr(world, 1, "defaultWorld")
	world = appendStr(world, 2, "DemoStore.sample")

	var root []byte
	root = appendStr(root, 1, "DemoApp")
	root = appendMsg(root, 5, flow)
	root = appendMsg(root, 7, world)
	return root
}

func writeTinySolidPNG(t *testing.T, path string, w, h int, c color.RGBA) {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	for y := 0; y < h; y++ {
		for x := 0; x < w; x++ {
			img.SetRGBA(x, y, c)
		}
	}
	f, err := os.Create(path)
	if err != nil {
		t.Fatalf("create png %s: %v", path, err)
	}
	defer f.Close()
	if err := png.Encode(f, img); err != nil {
		t.Fatalf("encode png %s: %v", path, err)
	}
}

func TestStebeLangNativeOnlyPipelineBypassesLegacyAnalyzerAndServesPNG(t *testing.T) {
	root := t.TempDir()
	appDir := filepath.Join(root, "DemoStebeApp")
	if err := os.MkdirAll(appDir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(appDir, "Demo.stebe"), []byte("module DemoFlow\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(filepath.Join(appDir, "Tests"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(appDir, "Tests", "ExerciseDemo.swift"), []byte("import Foundation\n@main struct ExerciseDemo { static func main() { print(\"PASS: ExerciseDemo\") } }\n"), 0o644); err != nil {
		t.Fatal(err)
	}

	// Write fixture app_graph.pb that our stub STEBE_LANG compiler will emit.
	graphFixturePath := filepath.Join(root, "fixture_app_graph.pb")
	if err := os.WriteFile(graphFixturePath, buildMinimalAppGraphPB(), 0o644); err != nil {
		t.Fatal(err)
	}

	// Stub STEBE_LANG binary supporting `dependencies` and `build <work> <outDir>`.
	stubCompiler := filepath.Join(root, "fake-stebe-lang.sh")
	compilerScript := `#!/usr/bin/env bash
set -euo pipefail
verb="$1"
if [[ "$verb" == "dependencies" ]]; then
    echo '{"Schemas":[],"Samples":[]}'
    exit 0
fi
if [[ "$verb" == "build" ]]; then
    out="$3"
    mkdir -p "$out/swift"
    printf 'DemoApp' > "$out/product-name"
    cp ` + "`" + `printf '%q' "` + graphFixturePath + `"` + "`" + ` "$out/app_graph.pb"
    printf 'STEBE COMPILER MAP ONLY\n' > "$out/map.txt"
    printf 'flow DemoFlow.DemoMainFlow states=[home]\n' > "$out/app.sig"
    cat > "$out/Application.swift" <<'EOF'
import SwiftUI
@main struct DemoAppApplication: App {
    var body: some Scene { WindowGroup { Text("Demo") } }
}
EOF
    cat > "$out/swift/DemoView.swift" <<'EOF'
import SwiftUI
struct DemoView: View { var body: some View { Text("Hello") } }
EOF
    cat > "$out/StebeStoryboardHost.swift" <<'EOF'
// Export-only storyboard host
EOF
    exit 0
fi
exit 1
`
	if err := os.WriteFile(stubCompiler, []byte(compilerScript), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("STEBE_LANG", stubCompiler)

	// Prepare a tiny native PNG + element_boxes fixture emitted by our stub storyboard script.
	pngFixture := filepath.Join(root, "sample.png")
	writeTinySolidPNG(t, pngFixture, 402, 874, color.RGBA{R: 245, G: 246, B: 250, A: 255})

	stubStoryboard := filepath.Join(root, "fake-storyboard.sh")
	storyboardScript := `#!/usr/bin/env bash
set -euo pipefail
swift_dir="$1"
host_swift="$2"
out_dir="$3"
test -d "$swift_dir"
test -f "$host_swift"
mkdir -p "$out_dir/renders"
stem="DemoMainFlow.home__defaultWorld__iphone-17-pro__light__default__defaultWorld"
cp "` + pngFixture + `" "$out_dir/renders/${stem}.reference.png"
cat > "$out_dir/renders/${stem}.element_boxes.json" <<'EOF'
{
  "appearance": "light",
  "device_profile_id": "iphone-17-pro",
  "dynamic_type_size": "default",
  "elements": [
    {
      "corner_radius_pt": 0,
      "design_token_names": [],
      "font_size_pt": 17,
      "frame_pt": { "height": 48, "width": 160, "x": 20, "y": 120 },
      "horizontal_alignment_mode": "leading",
      "intrinsic_text_width_pt": 90,
      "is_interactive": true,
      "is_text_truncated": false,
      "node_id": "open-sheet-btn",
      "parent_node_id": "",
      "rendered_text": "Open Sheet",
      "swift_component_name": "UIButton",
      "text_source_kind": "ELEMENT_TEXT_SOURCE_KIND_SCENARIO_DATA",
      "visual_origin": "ELEMENT_VISUAL_ORIGIN_NATIVE_APPLE_CONTROL"
    }
  ],
  "logical_height_pt": 874,
  "logical_width_pt": 402,
  "scenario_id": "defaultWorld",
  "screen_site_id": "DemoMainFlow.home",
  "state_id": "defaultWorld"
}
EOF
cat > "$out_dir/renders/render_manifest.json" <<EOF
[
  {
    "appearance": "light",
    "device_profile_id": "iphone-17-pro",
    "dynamic_type_size": "default",
    "element_boxes_json_path": "${stem}.element_boxes.json",
    "fragment_html_path": "",
    "reference_png_path": "${stem}.reference.png",
    "scenario_id": "defaultWorld",
    "screen_site_id": "DemoMainFlow.home",
    "state_id": "defaultWorld"
  }
]
EOF
`
	if err := os.WriteFile(stubStoryboard, []byte(storyboardScript), 0o755); err != nil {
		t.Fatal(err)
	}

	outDir := filepath.Join(root, "out")
	res, err := builder.BuildApplicationArtifacts(builder.BuildApplicationOptions{
		AppDirectory:       appDir,
		OutputDirectory:    outDir,
		SkipRender:         false,
		AnalyzerScriptPath: filepath.Join(root, "must_never_be_called_analyzer.sh"),
		ExporterScriptPath: stubStoryboard,
	})
	if err != nil {
		t.Fatalf("BuildApplicationArtifacts(.stebe) failed: %v", err)
	}

	if res.AstReport != nil {
		t.Fatalf("expected SwiftSyntax AstReport to be bypassed (nil) for .stebe projects")
	}
	if res.VisualParity != nil {
		t.Fatalf("expected Chrome VisualParity to be bypassed (nil) for .stebe projects")
	}
	if res.Graph.RenderBackend != "stebe_lang_native_catalyst" {
		t.Fatalf("RenderBackend = %q, want stebe_lang_native_catalyst", res.Graph.RenderBackend)
	}
	if res.Graph.AllScreensContactSheetPath != "layout.png" {
		t.Fatalf("AllScreensContactSheetPath = %q, want layout.png", res.Graph.AllScreensContactSheetPath)
	}
	if _, err := os.Stat(filepath.Join(outDir, "layout.png")); err != nil {
		t.Fatalf("expected layout.png to be generated: %v", err)
	}
	if _, err := os.Stat(filepath.Join(outDir, "layout.txt")); err != nil {
		t.Fatalf("expected layout.txt to be generated: %v", err)
	}
	if res.SignatureIndexPath != filepath.Join(outDir, "app.sig") {
		t.Fatalf("SignatureIndexPath = %q, want %q", res.SignatureIndexPath, filepath.Join(outDir, "app.sig"))
	}
	sigBytes, err := os.ReadFile(filepath.Join(outDir, "app.sig"))
	if err != nil {
		t.Fatalf("read app.sig: %v", err)
	}
	if strings.TrimSpace(string(sigBytes)) != "flow DemoFlow.DemoMainFlow states=[home]" {
		t.Fatalf("unexpected app.sig contents: %q", string(sigBytes))
	}

	// Verify map.txt stays strictly stebe-lang's map (no contradictory OBSERVED NATIVE OUTPUT).
	mapBytes, err := os.ReadFile(filepath.Join(outDir, "map.txt"))
	if err != nil {
		t.Fatalf("read map.txt: %v", err)
	}
	if strings.Contains(string(mapBytes), "OBSERVED NATIVE OUTPUT") || strings.TrimSpace(string(mapBytes)) != "STEBE COMPILER MAP ONLY" {
		t.Fatalf("map.txt was unexpectedly modified: %q", string(mapBytes))
	}

	// Verify RenderedFragments carries native PNG and empty FragmentHtmlPath.
	if len(res.Graph.RenderedFragments) != 1 {
		t.Fatalf("expected 1 rendered fragment, got %d", len(res.Graph.RenderedFragments))
	}
	frag := res.Graph.RenderedFragments[0]
	if frag.FragmentHtmlPath != "" || !strings.HasSuffix(frag.ReferencePngPath, ".reference.png") {
		t.Fatalf("unexpected fragment ref: html=%q png=%q", frag.FragmentHtmlPath, frag.ReferencePngPath)
	}

	// Verify stebe serve serves application_screen_graph.pb and the native PNG cleanly.
	canvasDir, err := filepath.Abs(filepath.Join("..", "..", "canvas"))
	if err != nil {
		t.Fatal(err)
	}
	srv, err := server.NewSpatialCanvasHTTPServer(server.SpatialCanvasServerConfig{
		AppDirectory:     appDir,
		OutputDirectory:  outDir,
		CanvasDirectory:  canvasDir,
		DisableAutoWatch: true,
	})
	if err != nil {
		t.Fatalf("NewSpatialCanvasHTTPServer: %v", err)
	}
	defer srv.Close()

	ts := httptest.NewServer(srv.Handler())
	defer ts.Close()

	pbResp, err := http.Get(ts.URL + "/artifacts/application_screen_graph.pb")
	if err != nil || pbResp.StatusCode != http.StatusOK {
		t.Fatalf("GET application_screen_graph.pb failed: err=%v", err)
	}
	pbBytes, _ := io.ReadAll(pbResp.Body)
	pbResp.Body.Close()
	var served stebev1.ApplicationScreenGraph
	if err := proto.Unmarshal(pbBytes, &served); err != nil {
		t.Fatalf("unmarshal served graph: %v", err)
	}
	if len(served.RenderedFragments) != 1 || served.RenderedFragments[0].ReferencePngPath == "" {
		t.Fatalf("served graph missing native PNG fragment: %+v", served.RenderedFragments)
	}

	pngResp, err := http.Get(ts.URL + "/artifacts/" + served.RenderedFragments[0].ReferencePngPath)
	if err != nil || pngResp.StatusCode != http.StatusOK {
		t.Fatalf("GET native PNG failed: err=%v status=%v", err, pngResp)
	}
	pngResp.Body.Close()
}

func TestOpticalRedlineErrorsFailStebeBuildAndPreserveArtifacts(t *testing.T) {
	root := t.TempDir()
	appDir := filepath.Join(root, "BrokenOpticalApp")
	if err := os.MkdirAll(filepath.Join(appDir, "Tests"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(appDir, "Demo.stebe"), []byte("module DemoFlow\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(appDir, "Tests", "ExerciseDemo.swift"), []byte("import Foundation\n@main struct ExerciseDemo { static func main() {} }\n"), 0o644); err != nil {
		t.Fatal(err)
	}

	graphFixturePath := filepath.Join(root, "fixture_app_graph.pb")
	if err := os.WriteFile(graphFixturePath, buildMinimalAppGraphPB(), 0o644); err != nil {
		t.Fatal(err)
	}

	stubCompiler := filepath.Join(root, "fake-stebe-lang.sh")
	compilerScript := `#!/usr/bin/env bash
set -euo pipefail
verb="$1"
if [[ "$verb" == "dependencies" ]]; then
    echo '{"Schemas":[],"Samples":[]}'
    exit 0
fi
if [[ "$verb" == "build" ]]; then
    out="$3"
    mkdir -p "$out/swift"
    printf 'DemoApp' > "$out/product-name"
    cp ` + "`" + `printf '%q' "` + graphFixturePath + `"` + "`" + ` "$out/app_graph.pb"
    printf 'STEBE MAP\n' > "$out/map.txt"
    cat > "$out/Application.swift" <<'EOF'
import SwiftUI
@main struct DemoAppApplication: App {
    var body: some Scene { WindowGroup { Text("Demo") } }
}
EOF
    cat > "$out/swift/DemoView.swift" <<'EOF'
import SwiftUI
struct DemoView: View { var body: some View { Text("Hello") } }
EOF
    cat > "$out/StebeStoryboardHost.swift" <<'EOF'
// Export-only storyboard host
EOF
    exit 0
fi
exit 1
`
	if err := os.WriteFile(stubCompiler, []byte(compilerScript), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("STEBE_LANG", stubCompiler)

	pngFixture := filepath.Join(root, "sample.png")
	writeTinySolidPNG(t, pngFixture, 402, 874, color.RGBA{R: 245, G: 246, B: 250, A: 255})

	// Storyboard emits a truncated label + sub-44pt interactive button -> optical_redline MUST exit 1!
	stubStoryboard := filepath.Join(root, "fake-broken-storyboard.sh")
	storyboardScript := `#!/usr/bin/env bash
set -euo pipefail
out_dir="$3"
mkdir -p "$out_dir/renders"
stem="DemoMainFlow.home__defaultWorld__iphone-17-pro__light__default__defaultWorld"
cp "` + pngFixture + `" "$out_dir/renders/${stem}.reference.png"
cat > "$out_dir/renders/${stem}.element_boxes.json" <<'EOF'
{
  "appearance": "light",
  "device_profile_id": "iphone-17-pro",
  "dynamic_type_size": "default",
  "elements": [
    {
      "corner_radius_pt": 0,
      "design_token_names": [],
      "font_size_pt": 17,
      "frame_pt": { "height": 20, "width": 20, "x": 20, "y": 120 },
      "horizontal_alignment_mode": "leading",
      "intrinsic_text_width_pt": 90,
      "is_interactive": true,
      "is_text_truncated": true,
      "node_id": "tiny-truncated-btn",
      "parent_node_id": "",
      "rendered_text": "Save…",
      "swift_component_name": "UIButton",
      "text_source_kind": "ELEMENT_TEXT_SOURCE_KIND_SCENARIO_DATA",
      "visual_origin": "ELEMENT_VISUAL_ORIGIN_NATIVE_APPLE_CONTROL"
    }
  ],
  "logical_height_pt": 874,
  "logical_width_pt": 402,
  "scenario_id": "defaultWorld",
  "screen_site_id": "DemoMainFlow.home",
  "state_id": "defaultWorld"
}
EOF
cat > "$out_dir/renders/render_manifest.json" <<EOF
[
  {
    "appearance": "light",
    "device_profile_id": "iphone-17-pro",
    "dynamic_type_size": "default",
    "element_boxes_json_path": "${stem}.element_boxes.json",
    "fragment_html_path": "",
    "reference_png_path": "${stem}.reference.png",
    "scenario_id": "defaultWorld",
    "screen_site_id": "DemoMainFlow.home",
    "state_id": "defaultWorld"
  }
]
EOF
`
	if err := os.WriteFile(stubStoryboard, []byte(storyboardScript), 0o755); err != nil {
		t.Fatal(err)
	}

	outDir := filepath.Join(root, "out-optical-fail")
	_, err := builder.BuildApplicationArtifacts(builder.BuildApplicationOptions{
		AppDirectory:       appDir,
		OutputDirectory:    outDir,
		SkipRender:         false,
		ExporterScriptPath: stubStoryboard,
	})
	if err == nil {
		t.Fatalf("expected BuildApplicationArtifacts to fail when optical_redline detects errors")
	}
	if !strings.Contains(err.Error(), "E_OPTICAL_REDLINE") {
		t.Fatalf("expected E_OPTICAL_REDLINE error, got:\n%v", err)
	}

	// Both layout.txt and layout.png must be preserved in --out even though the build failed!
	layoutTxt, rErr := os.ReadFile(filepath.Join(outDir, "layout.txt"))
	if rErr != nil {
		t.Fatalf("expected layout.txt to be preserved in %s on failure: %v", outDir, rErr)
	}
	if !strings.Contains(string(layoutTxt), "TEXT_TRUNCATED") || !strings.Contains(string(layoutTxt), "SMALL_HIT_TARGET") {
		t.Fatalf("expected preserved layout.txt to contain optical error codes, got:\n%s", string(layoutTxt))
	}
	if info, sErr := os.Stat(filepath.Join(outDir, "layout.png")); sErr != nil || info.Size() == 0 {
		t.Fatalf("expected non-empty layout.png to be preserved in %s on failure: err=%v", outDir, sErr)
	}
}

func TestBuildFailsWithoutVerificationUnlessExplicitlyAllowed(t *testing.T) {
	root := t.TempDir()
	appDir := filepath.Join(root, "NoTestsApp")
	if err := os.MkdirAll(appDir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(appDir, "Demo.stebe"), []byte("module DemoFlow\n"), 0o644); err != nil {
		t.Fatal(err)
	}

	graphFixturePath := filepath.Join(root, "fixture_app_graph.pb")
	if err := os.WriteFile(graphFixturePath, buildMinimalAppGraphPB(), 0o644); err != nil {
		t.Fatal(err)
	}
	stubCompiler := filepath.Join(root, "fake-stebe-lang.sh")
	compilerScript := `#!/usr/bin/env bash
set -euo pipefail
verb="$1"
if [[ "$verb" == "dependencies" ]]; then
    echo '{"Schemas":[],"Samples":[]}'
    exit 0
fi
if [[ "$verb" == "build" ]]; then
    out="$3"
    mkdir -p "$out/swift"
    printf 'DemoApp' > "$out/product-name"
    cp ` + "`" + `printf '%q' "` + graphFixturePath + `"` + "`" + ` "$out/app_graph.pb"
    cat > "$out/Application.swift" <<'EOF'
import SwiftUI
@main struct DemoAppApplication: App {
    var body: some Scene { WindowGroup { Text("Demo") } }
}
EOF
    cat > "$out/swift/DemoView.swift" <<'EOF'
import SwiftUI
struct DemoView: View { var body: some View { Text("Hello") } }
EOF
    exit 0
fi
exit 1
`
	if err := os.WriteFile(stubCompiler, []byte(compilerScript), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("STEBE_LANG", stubCompiler)

	_, err := builder.BuildApplicationArtifacts(builder.BuildApplicationOptions{
		AppDirectory:    appDir,
		OutputDirectory: filepath.Join(root, "out-fail"),
		SkipRender:      true,
	})
	if err == nil || !strings.Contains(err.Error(), "E_MISSING_VERIFICATION") {
		t.Fatalf("expected E_MISSING_VERIFICATION without Tests/ or StebeJourneyRunner.swift, got: %v", err)
	}

	res, err := builder.BuildApplicationArtifacts(builder.BuildApplicationOptions{
		AppDirectory:    appDir,
		OutputDirectory: filepath.Join(root, "out-optout"),
		SkipRender:      true,
		AllowUnverified: true,
	})
	if err != nil {
		t.Fatalf("expected AllowUnverified=true to pass, got: %v", err)
	}
	if !res.RenderSkipped {
		t.Fatalf("expected RenderSkipped=true")
	}
}
