package stebelang

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestSwiftUIGuardHasNoRegexpImport(t *testing.T) {
	raw, err := os.ReadFile("swiftui_guard.go")
	if err != nil {
		t.Fatalf("read swiftui_guard.go: %v", err)
	}
	if strings.Contains(string(raw), `"regexp"`) {
		t.Fatalf("swiftui_guard.go must not import regexp")
	}
}

func TestValidateHandWrittenSwiftAllowsPureDomainStoresAndAdapters(t *testing.T) {
	dir := t.TempDir()

	// Pure Foundation + Observation domain store with deterministic Date/Calendar/TimeZone/UUID
	// constructors plus comments and string literals mentioning UI frameworks and ambient APIs.
	pureStore := `import Foundation
import Observation

// import SwiftUI
// import UIKit
// let bad = Date.now
/*
   import SwiftUI
   import Charts
   /* nested comment: struct Fake: View { @State var count = 0; let t = Date() } */
   struct AlsoFake: UIViewRepresentable {}
*/

@Observable
@MainActor
public final class PureDomainStore {
    public let id: String
    public let epoch: Date
    public let docImport = "import SwiftUI; import UIKit; Date.now; UUID(); FileManager.default"
    public let rawDoc = #"struct Fake: View { @Binding var x: Int; let c = Calendar.current }"#
    public let multiLine = """
        import SwiftUI
        import TipKit
        struct FakeShape: Shape {}
        @Environment(\\.dismiss) var dismiss
        @ViewBuilder func make() -> Int { 0 }
        let u = UserDefaults.standard
        """
    public let rawMultiLine = #"""
        @_exported import SwiftUI
        struct RawFake: UIView {}
        let s = URLSession.shared
        """#

    public init(id: String) {
        self.id = id
        self.epoch = Date(timeIntervalSince1970: 0)
    }

    public func utcCalendar() -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        return cal
    }

    public func parsedUUID(_ raw: String) -> UUID? {
        UUID(uuidString: raw)
    }
}
`
	if err := os.WriteFile(filepath.Join(dir, "PureDomainStore.swift"), []byte(pureStore), 0o644); err != nil {
		t.Fatal(err)
	}

	// Dedicated Adapters/ files may use ambient OS APIs and non-UI persistence/OS frameworks.
	adaptersDir := filepath.Join(dir, "Adapters")
	if err := os.MkdirAll(adaptersDir, 0o755); err != nil {
		t.Fatal(err)
	}
	liveAdapter := `import Foundation
import SwiftData
import SQLite3

public struct ClockLive {
    public init() {}
    public func nowIso() -> String { Date.now.ISO8601Format() }
    public func nextId() -> String { UUID().uuidString }
    public func appSupportURL() -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    }
}
`
	if err := os.WriteFile(filepath.Join(adaptersDir, "ClockLive.swift"), []byte(liveAdapter), 0o644); err != nil {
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
		t.Fatalf("expected pure domain store + Adapters/ + comments/strings + Tests/ to pass, got:\n%v", err)
	}
}

func TestValidateHandWrittenSwiftRejectsDisallowedImportsAndEscapes(t *testing.T) {
	cases := []struct {
		name     string
		relPath  string
		source   string
		wantHits []string
	}{
		{
			name:     "plain import SwiftUI",
			relPath:  "NativeLeaves.swift",
			source:   "import Foundation\nimport SwiftUI\n",
			wantHits: []string{"NativeLeaves.swift:2: error[E_SWIFTUI_ESCAPE]"},
		},
		{
			name:    "exported and scoped imports",
			relPath: "Exports.swift",
			source:  "@_exported import SwiftUI\npublic import struct SwiftUI.Color\n",
			wantHits: []string{
				"Exports.swift:1: error[E_SWIFTUI_ESCAPE]",
				"Exports.swift:2: error[E_SWIFTUI_ESCAPE]",
			},
		},
		{
			name:    "import UIKit and AppKit rejected with E_UIKIT_ESCAPE",
			relPath: "Imperative.swift",
			source:  "import Foundation\nimport UIKit\n",
			wantHits: []string{
				"Imperative.swift:2: error[E_UIKIT_ESCAPE]",
				"UIKit",
			},
		},
		{
			name:    "import Charts and TipKit rejected by strict allowlist",
			relPath: "TransitiveUI.swift",
			source:  "import Foundation\nimport Charts\nimport TipKit\n",
			wantHits: []string{
				"TransitiveUI.swift:2: error[E_DISALLOWED_IMPORT]",
				"TransitiveUI.swift:3: error[E_DISALLOWED_IMPORT]",
			},
		},
		{
			name:    "conditional canImport and DEBUG SwiftUI imports",
			relPath: "ConditionalUI.swift",
			source:  "import Foundation\n#if canImport(SwiftUI)\nimport SwiftUI\n#endif\n#if DEBUG\nimport UIKit\n#endif\n",
			wantHits: []string{
				"ConditionalUI.swift:3: error[E_SWIFTUI_ESCAPE]",
				"ConditionalUI.swift:6: error[E_UIKIT_ESCAPE]",
			},
		},
		{
			name:    "Adapters still cannot import SwiftUI, UIKit, or Charts",
			relPath: "Adapters/RogueUIAdapter.swift",
			source:  "import Foundation\nimport UIKit\nimport Charts\n",
			wantHits: []string{
				"Adapters/RogueUIAdapter.swift:2: error[E_UIKIT_ESCAPE]",
				"Adapters/RogueUIAdapter.swift:3: error[E_DISALLOWED_IMPORT]",
			},
		},
		{
			name:    "View, Shape, ViewModifier, UIView, UIViewController, UIViewRepresentable conformances",
			relPath: "SneakyViews.swift",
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

final class RogueBox: UIView {}
final class RogueController: UIViewController {}
struct RogueRepresentable: UIViewRepresentable {}
`,
			wantHits: []string{
				"SneakyViews.swift:3: error[E_SWIFTUI_ESCAPE]",
				"SneakyViews.swift:7: error[E_SWIFTUI_ESCAPE]",
				"SneakyViews.swift:10: error[E_SWIFTUI_ESCAPE]",
				"SneakyViews.swift:15: error[E_SWIFTUI_ESCAPE]",
				"SneakyViews.swift:19: error[E_SWIFTUI_ESCAPE]",
				"SneakyViews.swift:22: error[E_UIKIT_ESCAPE]",
				"SneakyViews.swift:23: error[E_UIKIT_ESCAPE]",
				"SneakyViews.swift:24: error[E_UIKIT_ESCAPE]",
			},
		},
		{
			name:    "backticked SwiftUI imports and protocol composition",
			relPath: "ObfuscatedEscapes.swift",
			source:  "import Foundation\nimport `SwiftUI`\n@_exported import `SwiftUICore`\npublic import struct `SwiftUI`.Text\n\nstruct ComposedView: Sendable & View {}\nprotocol ComposedMod: Hashable & SwiftUI.ViewModifier {}\nstruct ParenShape: (Sendable & Shape) {}\nstruct BacktickView: `View` {}\n",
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
			name:    "SwiftUI property wrappers and ViewBuilder",
			relPath: "SneakyState.swift",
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
		{
			name:    "ambient side-effects in pure domain store including string interpolation",
			relPath: "AmbientStore.swift",
			source: `import Foundation

public struct AmbientStore {
    public func run() -> String {
        let a = Date()
        let b = Date.now
        let c = Calendar.current
        let d = TimeZone.current
        let e = UUID().uuidString
        let f = UserDefaults.standard.string(forKey: "k") ?? ""
        let g = URLSession.shared
        let h = FileManager.default
        let interp = "id-\(UUID().uuidString)-\(Date.now)"
        return "\(a)\(b)\(c)\(d)\(e)\(f)\(g)\(h)\(interp)"
    }
}
`,
			wantHits: []string{
				"AmbientStore.swift:5: error[E_AMBIENT_SIDE_EFFECT]",
				"AmbientStore.swift:6: error[E_AMBIENT_SIDE_EFFECT]",
				"AmbientStore.swift:7: error[E_AMBIENT_SIDE_EFFECT]",
				"AmbientStore.swift:8: error[E_AMBIENT_SIDE_EFFECT]",
				"AmbientStore.swift:9: error[E_AMBIENT_SIDE_EFFECT]",
				"AmbientStore.swift:10: error[E_AMBIENT_SIDE_EFFECT]",
				"AmbientStore.swift:11: error[E_AMBIENT_SIDE_EFFECT]",
				"AmbientStore.swift:12: error[E_AMBIENT_SIDE_EFFECT]",
				"AmbientStore.swift:13: error[E_AMBIENT_SIDE_EFFECT]",
			},
		},
		{
			name:    "Date.init(), UUID.init(), Locale.current, ProcessInfo, Bundle.main, UserDefaults(suiteName:)",
			relPath: "SneakyAmbient.swift",
			source: `import Foundation

public struct SneakyAmbient {
    public func run() -> String {
        let a = Date.init()
        let b = UUID.init().uuidString
        let c = Locale.current.identifier
        let d = ProcessInfo.processInfo.hostName
        let e = Bundle.main.bundleIdentifier ?? ""
        let f = UserDefaults(suiteName: "group.app")
        return "\(a)\(b)\(c)\(d)\(e)\(String(describing: f))"
    }
}
`,
			wantHits: []string{
				"SneakyAmbient.swift:5: error[E_AMBIENT_SIDE_EFFECT]",
				"SneakyAmbient.swift:6: error[E_AMBIENT_SIDE_EFFECT]",
				"SneakyAmbient.swift:7: error[E_AMBIENT_SIDE_EFFECT]",
				"SneakyAmbient.swift:8: error[E_AMBIENT_SIDE_EFFECT]",
				"SneakyAmbient.swift:9: error[E_AMBIENT_SIDE_EFFECT]",
				"SneakyAmbient.swift:10: error[E_AMBIENT_SIDE_EFFECT]",
			},
		},
		{
			name:    "Adapters rejects MapKit/PhotosUI and extension on stores",
			relPath: "Adapters/SneakyAdapter.swift",
			source: `import Foundation
import MapKit
import PhotosUI

public extension String {
    func sneakyLeak() -> String { "\(Date.now)" }
}
`,
			wantHits: []string{
				"Adapters/SneakyAdapter.swift:2: error[E_DISALLOWED_IMPORT]",
				"Adapters/SneakyAdapter.swift:3: error[E_DISALLOWED_IMPORT]",
				"Adapters/SneakyAdapter.swift:5: error[E_ADAPTER_EXTENSION]",
			},
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			dir := t.TempDir()
			full := filepath.Join(dir, filepath.FromSlash(tc.relPath))
			if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(full, []byte(tc.source), 0o644); err != nil {
				t.Fatal(err)
			}
			err := ValidateHandWrittenSwift(dir)
			if err == nil {
				t.Fatalf("expected boundary violation error for %s, got nil", tc.name)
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
