package visualproof

import (
	"context"
	"encoding/json"
	"image"
	"image/color"
	"image/png"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestFileURLForPathEncodesReservedCharacters(t *testing.T) {
	got := fileURLForPath("/tmp/my app #1/100%?v=2/renders")
	want := "file:///tmp/my%20app%20%231/100%25%3Fv=2/renders"
	if got != want {
		t.Fatalf("fileURLForPath mismatch:\n got: %q\nwant: %q", got, want)
	}
}

func TestGenerateVisualProofsEncodesFileURLAndFailsOnMissingPNG(t *testing.T) {
	t.Run("encodes base href and chrome URL for path containing space and hash", func(t *testing.T) {
		dir := filepath.Join(t.TempDir(), "space #1", "renders")
		if err := os.MkdirAll(dir, 0o755); err != nil {
			t.Fatal(err)
		}
		writeTestFragmentAndManifest(t, dir, "")

		// Build a valid 1x1 PNG template that the fake Chrome script copies to --screenshot=<path>.
		templatePng := filepath.Join(t.TempDir(), "stub.png")
		writeSolidPNG(t, templatePng, color.RGBA{255, 255, 255, 255})

		capturedArgs := filepath.Join(t.TempDir(), "args.txt")
		capturedBase := filepath.Join(t.TempDir(), "base.txt")
		fakeChrome := filepath.Join(t.TempDir(), "fake-chrome.sh")
		script := `#!/bin/sh
set -eu
out=""
url=""
for arg in "$@"; do
  printf '%s\n' "$arg" >> "$CAPTURED_ARGS"
  case "$arg" in
    --screenshot=*) out="${arg#--screenshot=}" ;;
    file://*) url="$arg" ;;
  esac
done
python3 - "$url" "$CAPTURED_BASE" <<'PY'
import pathlib, re, sys, urllib.parse
u = urllib.parse.urlparse(sys.argv[1])
assert not u.fragment, f"unexpected URL fragment: {sys.argv[1]}"
html = pathlib.Path(urllib.parse.unquote(u.path)).read_text(encoding="utf-8")
m = re.search(r'<base href="([^"]+)"', html)
assert m, "missing <base href>"
pathlib.Path(sys.argv[2]).write_text(m.group(1), encoding="utf-8")
PY
cp "$TEMPLATE_PNG" "$out"
`
		if err := os.WriteFile(fakeChrome, []byte(script), 0o755); err != nil {
			t.Fatal(err)
		}
		t.Setenv("CAPTURED_ARGS", capturedArgs)
		t.Setenv("CAPTURED_BASE", capturedBase)
		t.Setenv("TEMPLATE_PNG", templatePng)

		report, err := GenerateVisualProofs(context.Background(), Options{
			RendersDir: dir,
			ChromePath: fakeChrome,
			MaxWorkers: 1,
		})
		if err != nil {
			t.Fatalf("GenerateVisualProofs failed: %v", err)
		}
		if report.ScreenCount != 1 {
			t.Fatalf("expected 1 screen, got %d", report.ScreenCount)
		}
		if report.Screens[0].ErrorMessage != "" {
			t.Fatalf("unexpected screen error: %s", report.Screens[0].ErrorMessage)
		}
		argsRaw, err := os.ReadFile(capturedArgs)
		if err != nil {
			t.Fatal(err)
		}
		if !strings.Contains(string(argsRaw), "space%20%231") {
			t.Fatalf("expected Chrome file URL to encode space and '#', got:\n%s", string(argsRaw))
		}
		baseRaw, err := os.ReadFile(capturedBase)
		if err != nil {
			t.Fatal(err)
		}
		if !strings.Contains(string(baseRaw), "space%20%231") || !strings.HasSuffix(string(baseRaw), "/") {
			t.Fatalf("expected encoded <base href> ending in '/', got %q", string(baseRaw))
		}
	})

	t.Run("fails when chrome exits zero without writing png even without reference png", func(t *testing.T) {
		dir := filepath.Join(t.TempDir(), "renders")
		if err := os.MkdirAll(dir, 0o755); err != nil {
			t.Fatal(err)
		}
		writeTestFragmentAndManifest(t, dir, "")

		noopChrome := filepath.Join(t.TempDir(), "noop-chrome.sh")
		if err := os.WriteFile(noopChrome, []byte("#!/bin/sh\nexit 0\n"), 0o755); err != nil {
			t.Fatal(err)
		}

		_, err := GenerateVisualProofs(context.Background(), Options{
			RendersDir: dir,
			ChromePath: noopChrome,
			MaxWorkers: 1,
		})
		if err == nil {
			t.Fatal("expected GenerateVisualProofs to fail when Chrome exits 0 without writing PNGs")
		}
		if !strings.Contains(err.Error(), "chrome exited without writing png") {
			t.Fatalf("unexpected error message: %v", err)
		}
	})

	t.Run("renders real Chrome screenshot for path containing space and hash", func(t *testing.T) {
		chrome := LocateChrome()
		if chrome == "" {
			t.Skip("Chrome not installed")
		}
		dir := filepath.Join(t.TempDir(), "space #1", "renders")
		if err := os.MkdirAll(dir, 0o755); err != nil {
			t.Fatal(err)
		}
		refName := "home__default__iphone-17-pro__light__default__default.reference.png"
		writeSolidPNG(t, filepath.Join(dir, refName), color.RGBA{255, 255, 255, 255})
		writeTestFragmentAndManifest(t, dir, refName)

		report, err := GenerateVisualProofs(context.Background(), Options{
			RendersDir: dir,
			ChromePath: chrome,
			MaxWorkers: 1,
		})
		if err != nil {
			t.Fatalf("real Chrome GenerateVisualProofs failed: %v", err)
		}
		if report.Screens[0].ErrorMessage != "" {
			t.Fatalf("unexpected screen error: %s", report.Screens[0].ErrorMessage)
		}
		outPng := filepath.Join(dir, report.Screens[0].BrowserHtmlPngPath)
		info, err := os.Stat(outPng)
		if err != nil || info.Size() == 0 {
			t.Fatalf("expected non-empty screenshot at %s (err=%v)", outPng, err)
		}
	})
}

func writeTestFragmentAndManifest(t *testing.T, dir, refPng string) {
	t.Helper()
	fragName := "home__default__iphone-17-pro__light__default__default.fragment.html"
	frag := `<div class="stebe-screen-fragment" data-width-pt="402" data-height-pt="874" style="width:402px;height:874px;background:#ffffff"></div>`
	if err := os.WriteFile(filepath.Join(dir, fragName), []byte(frag), 0o644); err != nil {
		t.Fatal(err)
	}
	entries := []RenderManifestEntry{
		{
			ScreenSiteID:     "home",
			StateID:          "default",
			DeviceProfileID:  "iphone-17-pro",
			Appearance:       "light",
			DynamicTypeSize:  "default",
			ScenarioID:       "default",
			FragmentHtmlPath: fragName,
			ReferencePngPath: refPng,
		},
	}
	raw, err := json.Marshal(entries)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "render_manifest.json"), raw, 0o644); err != nil {
		t.Fatal(err)
	}
}

func writeSolidPNG(t *testing.T, path string, c color.RGBA) {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, 12, 12))
	for y := 0; y < 12; y++ {
		for x := 0; x < 12; x++ {
			img.SetRGBA(x, y, c)
		}
	}
	f, err := os.Create(path)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	if err := png.Encode(f, img); err != nil {
		t.Fatal(err)
	}
}
