package builder_test

import (
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/joshp123/stebe/gen/go/stebev1"
	"github.com/joshp123/stebe/internal/analyzer"
	"github.com/joshp123/stebe/internal/builder"
	"github.com/joshp123/stebe/internal/server"
	"google.golang.org/protobuf/proto"
)

func createZeroWrapperSwiftAppFixture(t *testing.T) string {
	t.Helper()
	dir := t.TempDir()

	writeFile := func(name, content string) {
		if err := os.WriteFile(filepath.Join(dir, name), []byte(content), 0o644); err != nil {
			t.Fatalf("write %s: %v", name, err)
		}
	}

	writeFile("CopyAndTokens.swift", `
import SwiftUI

enum AppCopy {
    enum Home {
        static let title = "Today's Meals"
        static let openRecipe = "Open recipe"
    }
    enum Sheet {
        static let ingredients = "Ingredients"
    }
}

extension Color {
    static let cardSurface = Color.white
}

struct MealDraftModel {
    let mealCount: Int
}
`)

	writeFile("Views.swift", `
import SwiftUI

struct SharedHeaderPill: View {
    var body: some View {
        Menu {
            Button("Switch week") {}
        } label: {
            Text(AppCopy.Home.title)
        }
    }
}

struct HomeRootView: View {
    @State private var showRecipe = false
    let draft = MealDraftModel(mealCount: 4)

    var body: some View {
        TabView {
            Tab("Meals", systemImage: "fork.knife") {
                MealsScreen(showRecipe: $showRecipe, draft: draft)
            }
            Tab("Saved", systemImage: "bookmark") {
                SavedScreen()
            }
        }
    }
}

struct MealsScreen: View {
    @Binding var showRecipe: Bool
    let draft: MealDraftModel

    var body: some View {
        VStack {
            SharedHeaderPill()
            Button(AppCopy.Home.openRecipe) { showRecipe = true }
        }
        .background(Color.cardSurface)
        .sheet(isPresented: $showRecipe) {
            RecipeDetailSheet()
        }
    }
}

struct SavedScreen: View {
    @State private var showRecipe = false
    var body: some View {
        VStack {
            SharedHeaderPill()
            Button(AppCopy.Home.openRecipe) { showRecipe = true }
        }
        .sheet(isPresented: $showRecipe) {
            RecipeDetailSheet()
        }
    }
}

struct RecipeDetailSheet: View {
    var body: some View {
        VStack {
            Text(AppCopy.Sheet.ingredients)
        }
    }
}
`)

	return dir
}

func TestZeroWrapperStaticBuildImpactHonestyAndDecoupledProtobufServer(t *testing.T) {
	appDir := createZeroWrapperSwiftAppFixture(t)
	outDir := filepath.Join(t.TempDir(), "stebe-out")

	// 1. Without --skip-render and with a missing exporter script, build fails loudly.
	_, err := builder.BuildApplicationArtifacts(builder.BuildApplicationOptions{
		AppDirectory:       appDir,
		OutputDirectory:    outDir,
		SkipRender:         false,
		ExporterScriptPath: filepath.Join(appDir, "missing_exporter.sh"),
	})
	if err == nil {
		t.Fatalf("expected error when SkipRender=false and exporter script is missing")
	}

	// 2. Static AST build publishes binary Protobuf graph + map.txt cleanly.
	res, err := builder.BuildApplicationArtifacts(builder.BuildApplicationOptions{
		AppDirectory:    appDir,
		OutputDirectory: outDir,
		SkipRender:      true,
	})
	if err != nil {
		t.Fatalf("BuildApplicationArtifacts failed: %v", err)
	}
	if !res.PublishedSnapshot {
		t.Fatalf("expected PublishedSnapshot=true")
	}

	// 3. Shared component blast radius (`SharedHeaderPill`) finds both MealsScreen and SavedScreen.
	pillImpact := analyzer.ComputeSymbolBlastRadius(res.Graph, res.AstReport, "SharedHeaderPill")
	if pillImpact.MatchedKind != "reusable_component" || len(pillImpact.AffectedScreenSites) != 2 {
		t.Fatalf("expected SharedHeaderPill to affect 2 screens, got kind=%s screens=%d", pillImpact.MatchedKind, len(pillImpact.AffectedScreenSites))
	}
	if len(pillImpact.UnverifiedNotes) == 0 {
		t.Fatalf("expected explicit unverified boundary notes for static/Menu screens")
	}

	// 4. Non-View domain model (`MealDraftModel`) traces to MealsScreen AND reports explicit unverified dataflow note.
	modelImpact := analyzer.ComputeSymbolBlastRadius(res.Graph, res.AstReport, "MealDraftModel")
	if !strings.HasPrefix(modelImpact.MatchedKind, "domain_or_store_symbol") || len(modelImpact.AffectedScreenSites) == 0 {
		t.Fatalf("expected MealDraftModel to match domain_or_store_symbol and trace to screens, got kind=%s screens=%d",
			modelImpact.MatchedKind, len(modelImpact.AffectedScreenSites))
	}

	// 5. Non-existent symbol returns explicit `unknown_symbol` status rather than silently reporting 0 screens!
	unknownImpact := analyzer.ComputeSymbolBlastRadius(res.Graph, res.AstReport, "CompletelyNonExistentWidget")
	if unknownImpact.VerificationStatus != "unknown_symbol" {
		t.Fatalf("expected unknown_symbol verification status, got %s", unknownImpact.VerificationStatus)
	}

	// 6. Decoupled HTTP server serves binary Protobuf bundle `/artifacts/application_screen_graph.pb` and viewer index.html.
	canvasDir, err := filepath.Abs(filepath.Join("..", "..", "canvas"))
	if err != nil {
		t.Fatalf("resolve canvas dir: %v", err)
	}
	srv, err := server.NewSpatialCanvasHTTPServer(server.SpatialCanvasServerConfig{
		AppDirectory:     appDir,
		OutputDirectory:  outDir,
		CanvasDirectory:  canvasDir,
		SkipRender:       true,
		DisableAutoWatch: true,
	})
	if err != nil {
		t.Fatalf("NewSpatialCanvasHTTPServer: %v", err)
	}
	defer srv.Close()

	ts := httptest.NewServer(srv.Handler())
	defer ts.Close()

	indexResp, err := http.Get(ts.URL + "/")
	if err != nil || indexResp.StatusCode != http.StatusOK {
		t.Fatalf("GET / failed: err=%v", err)
	}
	indexBytes, _ := io.ReadAll(indexResp.Body)
	indexResp.Body.Close()
	if !strings.Contains(string(indexBytes), "spatial_canvas_app.js") {
		t.Fatalf("expected index.html to load spatial_canvas_app.js")
	}

	pbResp, err := http.Get(ts.URL + "/artifacts/application_screen_graph.pb")
	if err != nil || pbResp.StatusCode != http.StatusOK {
		t.Fatalf("GET /artifacts/application_screen_graph.pb failed: err=%v", err)
	}
	pbBytes, _ := io.ReadAll(pbResp.Body)
	pbResp.Body.Close()

	var servedGraph stebev1.ApplicationScreenGraph
	if err := proto.Unmarshal(pbBytes, &servedGraph); err != nil {
		t.Fatalf("unmarshal served application_screen_graph.pb: %v", err)
	}
	if len(servedGraph.ScreenSites) < 3 {
		t.Fatalf("expected >= 3 screen sites in served Protobuf bundle, got %d", len(servedGraph.ScreenSites))
	}
}

func TestXcode27ProjectXcprojAndClassicPbxprojCompatibility(t *testing.T) {
	root := t.TempDir()
	pkgDir := filepath.Join(root, "SharedKit")
	appWorkspace := filepath.Join(root, "app")
	xcodeprojDir := filepath.Join(appWorkspace, "FieldNotes.xcodeproj")
	appFolder := filepath.Join(appWorkspace, "FieldNotes")
	excludedDir := filepath.Join(appFolder, "DesktopOnly")
	extraDir := filepath.Join(appWorkspace, "Sources", "Extra")

	for _, d := range []string{
		filepath.Join(pkgDir, "Sources", "SharedUI"),
		xcodeprojDir,
		appFolder,
		excludedDir,
		extraDir,
	} {
		if err := os.MkdirAll(d, 0o755); err != nil {
			t.Fatalf("mkdir %s: %v", d, err)
		}
	}

	mustWrite := func(path, content string) {
		if err := os.WriteFile(path, []byte(content), 0o644); err != nil {
			t.Fatalf("write %s: %v", path, err)
		}
	}

	mustWrite(filepath.Join(pkgDir, "Package.swift"), `// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SharedKit",
    platforms: [.iOS(.v18)],
    products: [
        .library(name: "SharedUI", targets: ["SharedUI"]),
    ],
    targets: [
        .target(name: "SharedUI"),
    ]
)
`)

	mustWrite(filepath.Join(pkgDir, "Sources", "SharedUI", "TagBadge.swift"), `import SwiftUI

public struct TagBadge: View {
    public let text: String
    public init(text: String) { self.text = text }
    public var body: some View {
        Text(text).padding(6)
    }
}
`)

	mustWrite(filepath.Join(appFolder, "FieldNotesApp.swift"), `import SwiftUI
import SharedUI

@main
struct FieldNotesApp: App {
    var body: some Scene {
        WindowGroup {
            NotesRootScreen()
        }
    }
}

struct NotesRootScreen: View {
    var body: some View {
        TabView {
            Tab("Notes", systemImage: "note.text") {
                NotesTabScreen()
            }
            Tab("Archive", systemImage: "archivebox") {
                ArchiveTabScreen()
            }
        }
    }
}

struct NotesTabScreen: View {
    @State private var showComposer = false
    var body: some View {
        NavigationStack {
            VStack {
                TagBadge(text: "Xcode 27")
                ExtraBannerView()
                Button("New Note") { showComposer = true }
            }
            .navigationTitle("Field Notes")
            .sheet(isPresented: $showComposer) {
                NoteComposerSheet()
            }
        }
    }
}

struct ArchiveTabScreen: View {
    var body: some View {
        NavigationStack {
            VStack {
                TagBadge(text: "Archived")
                Text("Past field notes")
            }
            .navigationTitle("Archive")
        }
    }
}

struct NoteComposerSheet: View {
    var body: some View {
        NavigationStack {
            VStack {
                TagBadge(text: "Draft")
                Text("Write observation")
            }
            .navigationTitle("New Note")
        }
    }
}
`)

	// Excluded desktop file inside synchronized folder; must be filtered out via membership-exceptions.
	mustWrite(filepath.Join(excludedDir, "ExcludedDesktopScreen.swift"), `import SwiftUI

struct ExcludedDesktopScreen: View {
    var body: some View {
        Text("Should never enter iOS target")
    }
}
`)

	mustWrite(filepath.Join(extraDir, "ExtraBannerView.swift"), `import SwiftUI

struct ExtraBannerView: View {
    var body: some View {
        Text("Synced from nested group")
    }
}
`)

	xcprojContent := `{
  // Xcode 27 project.xcproj format with comments and trailing commas
  /* Multi-line comment */
  "default-configuration": "Release",
  "configurations": [
    "Debug",
    "Release",
  ],
  "localizations": {
    "development": "en",
    "supported": [
      "Base",
    ],
  },
  "packages": [
    {
      "kind": "local",
      "path": "../SharedKit",
    },
  ],
  "files": [
    {
      "kind": "folder",
      "path": "FieldNotes",
      "target-membership": [
        "FieldNotes",
      ],
      "membership-exceptions": [
        {
          "target": "FieldNotes",
          "exclusions": [
            "DesktopOnly/ExcludedDesktopScreen.swift",
          ],
        },
      ],
    },
    {
      "kind": "group",
      "path": "Sources/Extra",
      "children": [
        { "path": "ExtraBannerView.swift", "id": "000000000000000300000001", "target-membership": [ "FieldNotes/compile-sources" ] },
      ],
    },
    {
      "kind": "group",
      "name": "Products",
      "children": [
        { "path": "<PRODUCTS>/FieldNotes.app", "id": "000000000000000000000120", "type": "wrapper.application", "index": false },
      ],
    },
  ],
  "targets": [
    {
      "name": "FieldNotes",
      "id": "000000000000000100000000",
      "product": "Products/FieldNotes.app",
      "product-type": "application",
      "build-phases": [
        "compile-sources",
        "frameworks",
        "resources",
      ],
      "package-product-members": [
        {
          "package": "SharedKit",
          "product-name": "SharedUI",
          "build-phase": { "build-phase": "frameworks" },
        },
      ],
      "build-settings": {
        "PRODUCT_BUNDLE_IDENTIFIER": "devplaceholder.$(PROJECT_UNIQUE_VALUE:identifier).$(PRODUCT_NAME:rfc1034identifier)",
        "PRODUCT_BUNDLE_IDENTIFIER[config=Debug]": "dev.stebe.fieldnotes.debug",
        "PRODUCT_NAME": "$(TARGET_NAME)",
        "SWIFT_APPROACHABLE_CONCURRENCY": "YES",
        "SWIFT_DEFAULT_ACTOR_ISOLATION": "MainActor",
        "SWIFT_VERSION": "5.0",
      },
    },
  ],
  "build-settings": {
    "PROJECT_UNIQUE_VALUE": "12345",
    "SWIFT_OPTIMIZATION_LEVEL[config=Debug]": "-Onone",
  },
  "last-upgrade": "27.0",
  "last-swift-update": "27.0",
}
`
	xcprojPath := filepath.Join(xcodeprojDir, "project.xcproj")
	mustWrite(xcprojPath, xcprojContent)

	expectedDefaultOut := filepath.Join(appWorkspace, ".stebe-out")

	for _, targetArg := range []string{xcodeprojDir, xcprojPath, appWorkspace} {
		gotOut, err := builder.ResolveDefaultOutputDirectory(targetArg, "")
		if err != nil {
			t.Fatalf("ResolveDefaultOutputDirectory(%s): %v", targetArg, err)
		}
		if gotOut != expectedDefaultOut {
			t.Fatalf("ResolveDefaultOutputDirectory(%s) = %s, want %s", targetArg, gotOut, expectedDefaultOut)
		}

		outDir := filepath.Join(t.TempDir(), "out")
		res, err := builder.BuildApplicationArtifacts(builder.BuildApplicationOptions{
			AppDirectory:    targetArg,
			OutputDirectory: outDir,
			SkipRender:      true,
		})
		if err != nil {
			t.Fatalf("BuildApplicationArtifacts(%s) failed: %v", targetArg, err)
		}

		seenTypes := map[string]bool{}
		for _, v := range res.AstReport.Views {
			seenTypes[v.TypeName] = true
		}
		for _, want := range []string{"NotesRootScreen", "NoteComposerSheet", "ExtraBannerView", "TagBadge"} {
			if !seenTypes[want] {
				t.Fatalf("target %s: expected view %s in AST report, got %v", targetArg, want, seenTypes)
			}
		}
		if seenTypes["ExcludedDesktopScreen"] {
			t.Fatalf("target %s: ExcludedDesktopScreen should have been filtered by membership-exceptions", targetArg)
		}

		impact := analyzer.ComputeSymbolBlastRadius(res.Graph, res.AstReport, "TagBadge")
		if len(impact.AffectedScreenSites) < 2 {
			t.Fatalf("target %s: expected TagBadge from local Swift package to impact >= 2 screens, got %d", targetArg, len(impact.AffectedScreenSites))
		}
	}

	// Verify classic project.pbxproj backwards compatibility on bundled examples/Trailbook/Trailbook.xcodeproj.
	trailbookProj, err := filepath.Abs(filepath.Join("..", "..", "examples", "Trailbook", "Trailbook.xcodeproj"))
	if err != nil {
		t.Fatalf("resolve Trailbook.xcodeproj: %v", err)
	}
	for _, legacyArg := range []string{trailbookProj, filepath.Join(trailbookProj, "project.pbxproj")} {
		res, err := builder.BuildApplicationArtifacts(builder.BuildApplicationOptions{
			AppDirectory:    legacyArg,
			OutputDirectory: filepath.Join(t.TempDir(), "trailbook-out"),
			SkipRender:      true,
		})
		if err != nil {
			t.Fatalf("classic pbxproj build (%s) failed: %v", legacyArg, err)
		}
		if len(res.Graph.ScreenSites) < 3 {
			t.Fatalf("classic pbxproj (%s): expected >= 3 screens, got %d", legacyArg, len(res.Graph.ScreenSites))
		}
	}
}
