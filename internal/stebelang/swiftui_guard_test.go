package stebelang

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestValidateHandWrittenSwiftAllowsPureDomainStores(t *testing.T) {
	dir := t.TempDir()

	// Real SyncUpsStore.swift (Foundation + Observation) must pass cleanly.
	syncUpsStore, err := os.ReadFile("../../lang/examples/syncups/SyncUpsStore.swift")
	if err != nil {
		t.Fatalf("read SyncUpsStore.swift: %v", err)
	}
	if err := os.WriteFile(filepath.Join(dir, "SyncUpsStore.swift"), syncUpsStore, 0o644); err != nil {
		t.Fatal(err)
	}

	// Additional pure Foundation / Observation / SwiftData / SQLite3 / EventKit store
	// plus comments and string literals mentioning SwiftUI must all pass cleanly.
	pureStore := `import Foundation
import Observation
import SwiftData
import SQLite3
import EventKit

// import SwiftUI
/*
   import SwiftUI
   /* nested comment: struct Fake: View { @State var count = 0 } */
   struct AlsoFake: ViewModifier {}
*/

public struct RecordViewModel: Codable, Identifiable, Sendable {
    public let id: String
    public let docImport = "import SwiftUI"
    public let rawDoc = #"struct Fake: View { @Binding var x: Int }"#
    public let multiLine = """
        import SwiftUI
        struct FakeShape: Shape {}
        @Environment(\.dismiss) var dismiss
        @ViewBuilder func make() -> Int { 0 }
        """
    public let rawMultiLine = #"""
        @_exported import SwiftUI
        struct RawFake: View {}
        """#
}
`
	if err := os.WriteFile(filepath.Join(dir, "PureDomainStore.swift"), []byte(pureStore), 0o644); err != nil {
		t.Fatal(err)
	}

	// Tests/ subdirectory is excluded from hand-written source scanning.
	if err := os.MkdirAll(filepath.Join(dir, "Tests"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "Tests", "ExerciseStore.swift"), []byte("import SwiftUI\nstruct TestHelper: View { var body: some View { EmptyView() } }\n"), 0o644); err != nil {
		t.Fatal(err)
	}

	if err := ValidateHandWrittenSwift(dir); err != nil {
		t.Fatalf("expected pure domain stores + comments/strings + Tests/ to pass, got:\n%v", err)
	}
}

func TestValidateHandWrittenSwiftRejectsSwiftUIEscapesWithExactFileAndLine(t *testing.T) {
	cases := []struct {
		name     string
		file     string
		source   string
		wantHits []string
	}{
		{
			name:     "plain import SwiftUI",
			file:     "NativeLeaves.swift",
			source:   "import Foundation\nimport SwiftUI\n",
			wantHits: []string{"NativeLeaves.swift:2: error[E_SWIFTUI_ESCAPE]"},
		},
		{
			name:   "exported and scoped imports",
			file:   "Exports.swift",
			source: "@_exported import SwiftUI\npublic import struct SwiftUI.Color\n",
			wantHits: []string{
				"Exports.swift:1: error[E_SWIFTUI_ESCAPE]",
				"Exports.swift:2: error[E_SWIFTUI_ESCAPE]",
			},
		},
		{
			name: "View, Shape, ViewModifier, and multiline conformance",
			file: "SneakyViews.swift",
			source: `import Foundation

public struct SneakyCard: View {
    public var body: Int { 0 }
}

private struct SneakyArc: Shape {
}

struct SneakyMod: Equatable, ViewModifier {
}

struct MultiLineView<T: Equatable>:
    Sendable,
    SwiftUI.View
{
}

extension MyModel: View {
}
`,
			wantHits: []string{
				"SneakyViews.swift:3: error[E_SWIFTUI_ESCAPE]",
				"SneakyViews.swift:7: error[E_SWIFTUI_ESCAPE]",
				"SneakyViews.swift:10: error[E_SWIFTUI_ESCAPE]",
				"SneakyViews.swift:15: error[E_SWIFTUI_ESCAPE]",
				"SneakyViews.swift:19: error[E_SWIFTUI_ESCAPE]",
			},
		},
		{
			name: "backticked SwiftUI imports and protocol composition",
			file: "ObfuscatedEscapes.swift",
			source: "import Foundation\nimport `SwiftUI`\n@_exported import `SwiftUICore`\npublic import struct `SwiftUI`.Text\n\nstruct ComposedView: Sendable & View {}\nprotocol ComposedMod: Hashable & SwiftUI.ViewModifier {}\nstruct ParenShape: (Sendable & Shape) {}\nstruct BacktickView: `View` {}\n",
			wantHits: []string{
				"ObfuscatedEscapes.swift:2: error[E_SWIFTUI_ESCAPE]",
				"ObfuscatedEscapes.swift:3: error[E_SWIFTUI_ESCAPE]",
				"ObfuscatedEscapes.swift:4: error[E_SWIFTUI_ESCAPE]",
				"ObfuscatedEscapes.swift:6: error[E_SWIFTUI_ESCAPE]",
				"ObfuscatedEscapes.swift:7: error[E_SWIFTUI_ESCAPE]",
				"ObfuscatedEscapes.swift:8: error[E_SWIFTUI_ESCAPE]",
				"ObfuscatedEscapes.swift:9: error[E_SWIFTUI_ESCAPE]",
			},
		},
		{
			name: "SwiftUI property wrappers and ViewBuilder",
			file: "SneakyState.swift",
			source: `import Foundation

struct Holder {
    @State var flag = false
    @Binding var title: String
    @Environment(\.dismiss) var dismiss
    @ViewBuilder func make() -> Int { 0 }
}
`,
			wantHits: []string{
				"SneakyState.swift:4: error[E_SWIFTUI_ESCAPE]",
				"SneakyState.swift:5: error[E_SWIFTUI_ESCAPE]",
				"SneakyState.swift:6: error[E_SWIFTUI_ESCAPE]",
				"SneakyState.swift:7: error[E_SWIFTUI_ESCAPE]",
			},
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			dir := t.TempDir()
			if err := os.WriteFile(filepath.Join(dir, tc.file), []byte(tc.source), 0o644); err != nil {
				t.Fatal(err)
			}
			err := ValidateHandWrittenSwift(dir)
			if err == nil {
				t.Fatalf("expected E_SWIFTUI_ESCAPE error for %s, got nil", tc.name)
			}
			msg := err.Error()
			for _, want := range tc.wantHits {
				if !strings.Contains(msg, want) {
					t.Errorf("missing expected diagnostic %q in:\n%s", want, msg)
				}
			}
		})
	}
}

func TestSwiftUIEscapeEnforcedByRunAndCompileApplication(t *testing.T) {
	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, "App.stebe"), []byte("module Demo\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "NativeLeaves.swift"), []byte("import SwiftUI\npublic struct Leaf: View { public var body: some View { Text(\"hi\") } }\n"), 0o644); err != nil {
		t.Fatal(err)
	}

	// Point STEBE_LANG to a nonexistent path to prove E_SWIFTUI_ESCAPE fires BEFORE invoking stebe-lang.
	t.Setenv("STEBE_LANG", filepath.Join(dir, "must-not-run-compiler"))

	if err := Run("check", dir); err == nil || !strings.Contains(err.Error(), "E_SWIFTUI_ESCAPE") {
		t.Fatalf("Run(check) should fail with E_SWIFTUI_ESCAPE, got: %v", err)
	}
	if err := Run("build", dir, filepath.Join(dir, "out")); err == nil || !strings.Contains(err.Error(), "E_SWIFTUI_ESCAPE") {
		t.Fatalf("Run(build) should fail with E_SWIFTUI_ESCAPE, got: %v", err)
	}
	if _, err := CompileApplication(dir, filepath.Join(dir, "out2"), t.TempDir()); err == nil || !strings.Contains(err.Error(), "E_SWIFTUI_ESCAPE") {
		t.Fatalf("CompileApplication should fail with E_SWIFTUI_ESCAPE, got: %v", err)
	}
}
