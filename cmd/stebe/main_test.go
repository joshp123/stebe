package main

import (
	"os"
	"path/filepath"
	"testing"
)

func TestStebeSigCLIRouting(t *testing.T) {
	root := t.TempDir()
	appDir := filepath.Join(root, "SigDemo")
	if err := os.MkdirAll(appDir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(appDir, "Demo.stebe"), []byte("module Demo\n"), 0o644); err != nil {
		t.Fatal(err)
	}

	calledLog := filepath.Join(root, "called.txt")
	stub := filepath.Join(root, "fake-stebe-lang.sh")
	script := `#!/usr/bin/env bash
set -euo pipefail
verb="$1"
if [[ "$verb" == "dependencies" ]]; then
    echo '{"Schemas":[],"Samples":[]}'
    exit 0
fi
if [[ "$verb" == "sig" ]]; then
    printf '%s\n' "$verb" > "` + calledLog + `"
    printf 'view Demo.Home\n'
    exit 0
fi
exit 1
`
	if err := os.WriteFile(stub, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("STEBE_LANG", stub)

	if code := runStebeCLI([]string{"sig", appDir}); code != 0 {
		t.Fatalf("runStebeCLI(sig, appDir) = %d, want 0", code)
	}
	got, err := os.ReadFile(calledLog)
	if err != nil {
		t.Fatalf("expected stub stebe-lang sig to be called: %v", err)
	}
	if string(got) != "sig\n" {
		t.Fatalf("recorded verb = %q, want %q", string(got), "sig\n")
	}

	// Missing argument or non-.stebe directory should exit with usage code 2.
	if code := runStebeCLI([]string{"sig"}); code != 2 {
		t.Fatalf("runStebeCLI(sig) = %d, want 2", code)
	}
	nonStebeDir := filepath.Join(root, "EmptyDir")
	if err := os.MkdirAll(nonStebeDir, 0o755); err != nil {
		t.Fatal(err)
	}
	if code := runStebeCLI([]string{"sig", nonStebeDir}); code != 2 {
		t.Fatalf("runStebeCLI(sig, nonStebeDir) = %d, want 2", code)
	}
}

func TestStebeCheckCLIRejectsHandWrittenSwiftUI(t *testing.T) {
	appDir := t.TempDir()
	if err := os.WriteFile(filepath.Join(appDir, "Demo.stebe"), []byte("module Demo;\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(appDir, "Rogue.swift"), []byte("import SwiftUI\nstruct Rogue: View { var body: some View { EmptyView() } }\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	t.Setenv("STEBE_LANG", filepath.Join(appDir, "must-not-run"))

	if code := runStebeCLI([]string{"check", appDir}); code != 1 {
		t.Fatalf("runStebeCLI(check, rogueApp) = %d, want 1", code)
	}
	if code := runStebeCLI([]string{"check"}); code != 2 {
		t.Fatalf("runStebeCLI(check) = %d, want 2", code)
	}
}

func TestStebeBuildNoRenderFlagAlias(t *testing.T) {
	root := t.TempDir()
	appDir := filepath.Join(root, "Demo")
	if err := os.MkdirAll(filepath.Join(appDir, "Tests"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(appDir, "Demo.stebe"), []byte("module Demo;\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(appDir, "Tests", "ExerciseDemo.swift"), []byte("import Foundation\n@main struct ExerciseDemo { static func main() {} }\n"), 0o644); err != nil {
		t.Fatal(err)
	}

	stub := filepath.Join(root, "fake-stebe-lang.sh")
	script := `#!/usr/bin/env bash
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
    : > "$out/app_graph.pb"
    cat > "$out/Application.swift" <<'EOF'
import SwiftUI
@main struct DemoApp: App { var body: some Scene { WindowGroup { Text("Hi") } } }
EOF
    exit 0
fi
exit 1
`
	if err := os.WriteFile(stub, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("STEBE_LANG", stub)

	outDir := filepath.Join(root, "out")
	if code := runStebeCLI([]string{"build", appDir, "--out", outDir, "--no-render"}); code != 0 {
		t.Fatalf("runStebeCLI(build, --no-render) = %d, want 0", code)
	}
}

func TestStebeFmtCLIRouting(t *testing.T) {
	root := t.TempDir()
	appDir := filepath.Join(root, "FmtDemo")
	if err := os.MkdirAll(appDir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(appDir, "Demo.stebe"), []byte("module Demo;\n"), 0o644); err != nil {
		t.Fatal(err)
	}

	calledLog := filepath.Join(root, "fmt-called.txt")
	stub := filepath.Join(root, "fake-stebe-fmt.sh")
	script := `#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" > "` + calledLog + `"
if [[ "$*" == *"--check"* && -f "` + filepath.Join(root, "force-dirty") + `" ]]; then
    echo "Demo.stebe" >&2
    exit 1
fi
exit 0
`
	if err := os.WriteFile(stub, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("STEBE_LANG", stub)

	// Both `stebe fmt <dir> --check` and `stebe fmt --check <dir>` route cleanly.
	if code := runStebeCLI([]string{"fmt", appDir}); code != 0 {
		t.Fatalf("runStebeCLI(fmt, appDir) = %d, want 0", code)
	}
	if code := runStebeCLI([]string{"fmt", "--check", appDir}); code != 0 {
		t.Fatalf("runStebeCLI(fmt, --check, appDir) = %d, want 0", code)
	}
	if code := runStebeCLI([]string{"fmt", appDir, "--check"}); code != 0 {
		t.Fatalf("runStebeCLI(fmt, appDir, --check) = %d, want 0", code)
	}
	got, err := os.ReadFile(calledLog)
	if err != nil {
		t.Fatalf("expected stub stebe-lang fmt to be called: %v", err)
	}
	want := "fmt " + appDir + " --check\n"
	if string(got) != want {
		t.Fatalf("recorded args = %q, want %q", string(got), want)
	}

	// Non-zero exit from --check propagates as exit 1.
	if err := os.WriteFile(filepath.Join(root, "force-dirty"), []byte("1"), 0o644); err != nil {
		t.Fatal(err)
	}
	if code := runStebeCLI([]string{"fmt", "--check", appDir}); code != 1 {
		t.Fatalf("runStebeCLI(fmt, --check, dirty) = %d, want 1", code)
	}

	// Missing arg or non-.stebe directory returns usage code 2.
	if code := runStebeCLI([]string{"fmt"}); code != 2 {
		t.Fatalf("runStebeCLI(fmt) = %d, want 2", code)
	}
	emptyDir := filepath.Join(root, "EmptyDir")
	if err := os.MkdirAll(emptyDir, 0o755); err != nil {
		t.Fatal(err)
	}
	if code := runStebeCLI([]string{"fmt", emptyDir}); code != 2 {
		t.Fatalf("runStebeCLI(fmt, emptyDir) = %d, want 2", code)
	}
}
