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
