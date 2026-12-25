// Package builder orchestrates the single-source zero-wrapper Stebe compiler pipeline:
//  1. SwiftSyntax AST extraction (`ast_analysis.json`)
//  2. Headless Mac Catalyst mounted graph exploration + CoreText HTML fragment export (`run_exporter.sh`)
//  3. Built-in headless Chrome PNG contact sheets & Catalyst-vs-HTML pixel parity (`visualproof`)
//  4. Atomic publication of binary Protobuf manifests (`application_screen_graph.pb`,
//     `sample_data_scenarios.pb`, `renders/*.element_boxes.pb`) and dense agent text map (`map.txt`).
package builder

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strings"
	"time"

	"github.com/joshp123/stebe/gen/go/stebev1"
	"github.com/joshp123/stebe/internal/analyzer"
	"github.com/joshp123/stebe/internal/stebelang"
	"github.com/joshp123/stebe/internal/visualproof"
	"google.golang.org/protobuf/encoding/protojson"
	"google.golang.org/protobuf/proto"
)

// BuildApplicationOptions configures a Stebe build invocation.
type BuildApplicationOptions struct {
	AppDirectory        string
	OutputDirectory     string
	SkipRender          bool
	SkipVisualProof     bool
	AllowUnverified     bool
	AnalyzerScriptPath  string
	ExporterScriptPath  string
	PreRenderedBoxesDir string
}

// BuildApplicationResult holds the compiled Protobuf manifests and output locations.
type BuildApplicationResult struct {
	BuildID                  string
	OutputDirectory          string
	ContactSheetPath         string
	SignatureIndexPath       string
	AstReport                *analyzer.AstAnalysisReport
	RuntimeManifest          *analyzer.DerivedRuntimeManifest
	Graph                    *stebev1.ApplicationScreenGraph
	ScenarioManifest         *stebev1.SampleDataScenarioManifest
	VisualParity             *visualproof.VisualParityReport
	ExporterInvoked          bool
	ExporterOutput           string
	RenderSkipped            bool
	InspectedRenderedBoxSets int
	PublishedSnapshot        bool
}

// ExternalBuildStatusFile records the latest build outcome in `<outDir>/build_status.json` so a failed
// `stebe build` or `stebe xcode-phase` immediately flips any running `stebe serve` viewer out of "In sync".
type ExternalBuildStatusFile struct {
	Status          string `json:"status"` // "ok" | "failed"
	BuildID         string `json:"buildId,omitempty"`
	SourceTreeHash  string `json:"sourceTreeHash"`
	ErrorMessage    string `json:"error,omitempty"`
	UpdatedAtUnixMs int64  `json:"updatedAtUnixMs"`
}

// ResolveDefaultOutputDirectory computes `<appDir>/.stebe-out` (or `<parent>/.stebe-out` when `<appDir>` is an `.xcodeproj` / `project.xcproj`).
func ResolveDefaultOutputDirectory(absAppDir, explicitOutDir string) (string, error) {
	if explicitOutDir != "" {
		return filepath.Abs(explicitOutDir)
	}
	_, isProj, projParent, err := analyzer.InspectTargetInputPath(absAppDir)
	if err == nil && isProj {
		return filepath.Abs(filepath.Join(projParent, ".stebe-out"))
	}
	return filepath.Abs(filepath.Join(absAppDir, ".stebe-out"))
}

func writeExternalBuildStatus(absOutDir string, st ExternalBuildStatusFile) {
	_ = os.MkdirAll(absOutDir, 0o755)
	if raw, err := json.MarshalIndent(st, "", "  "); err == nil {
		_ = os.WriteFile(filepath.Join(absOutDir, "build_status.json"), append(raw, '\n'), 0o644)
	}
}

// BuildApplicationArtifacts compiles an untouched SwiftUI application + scenarios into an isolated
// staging directory and atomically swaps the published output bundle on success.
func BuildApplicationArtifacts(opts BuildApplicationOptions) (res *BuildApplicationResult, retErr error) {
	absAppDir, isProjTarget, _, err := analyzer.InspectTargetInputPath(opts.AppDirectory)
	if err != nil {
		return nil, fmt.Errorf("resolve app directory: %w", err)
	}
	info, statErr := os.Stat(absAppDir)
	if statErr != nil || (!info.IsDir() && !isProjTarget) {
		return nil, fmt.Errorf("app target %q does not exist", absAppDir)
	}

	absOutDir, err := ResolveDefaultOutputDirectory(absAppDir, opts.OutputDirectory)
	if err != nil {
		return nil, fmt.Errorf("resolve output directory: %w", err)
	}
	if err := os.MkdirAll(filepath.Dir(absOutDir), 0o755); err != nil {
		return nil, fmt.Errorf("create output parent directory: %w", err)
	}

	var sourceHash string
	defer func() {
		if retErr != nil && absOutDir != "" {
			writeExternalBuildStatus(absOutDir, ExternalBuildStatusFile{
				Status:          "failed",
				SourceTreeHash:  sourceHash,
				ErrorMessage:    retErr.Error(),
				UpdatedAtUnixMs: time.Now().UnixMilli(),
			})
		}
	}()

	stagingDir, err := os.MkdirTemp(filepath.Dir(absOutDir), ".stebe-stage-*")
	if err != nil {
		return nil, fmt.Errorf("create staging directory: %w", err)
	}
	defer os.RemoveAll(stagingDir)

	rendersDir := filepath.Join(stagingDir, "renders")
	if err := os.MkdirAll(rendersDir, 0o755); err != nil {
		return nil, fmt.Errorf("create staging renders dir: %w", err)
	}

	sourceHash, err = analyzer.ComputeSourceTreeHash(absAppDir)
	if err != nil {
		return nil, fmt.Errorf("hash Swift sources: %w", err)
	}

	isStebe := stebelang.IsProject(absAppDir)
	nowMs := time.Now().UnixMilli()
	buildID := fmt.Sprintf("b-%s-%d", sourceHash[:8], nowMs%1000000)

	if isStebe {
		return buildStebeLangApplicationArtifacts(opts, absAppDir, absOutDir, stagingDir, rendersDir, sourceHash, buildID, nowMs)
	}

	swiftTarget := absAppDir

	// 1. Run SwiftSyntax AST pass across all application Swift directories.
	astReport, astRawJSON, err := analyzer.RunSwiftSyntaxAnalysis(swiftTarget, opts.AnalyzerScriptPath)
	if err != nil {
		return nil, err
	}
	astPath := filepath.Join(stagingDir, "ast_analysis.json")
	if err := os.WriteFile(astPath, astRawJSON, 0o644); err != nil {
		return nil, fmt.Errorf("write ast_analysis.json: %w", err)
	}

	res = &BuildApplicationResult{
		BuildID:         buildID,
		OutputDirectory: absOutDir,
		AstReport:       astReport,
	}

	// 2. Run headless Mac Catalyst explorer & CoreText HTML exporter unless --skip-render was passed.
	var runtimeManifest *analyzer.DerivedRuntimeManifest
	if opts.SkipRender {
		res.RenderSkipped = true
	} else {
		exporterScript := opts.ExporterScriptPath
		if exporterScript == "" {
			exporterScript = analyzer.ResolveRepoScriptPath(absAppDir, filepath.Join("swift", "StebeLayerExporter", "run_exporter.sh"))
		}
		if exporterScript == "" {
			return nil, fmt.Errorf("StebeLayerExporter script (swift/StebeLayerExporter/run_exporter.sh) not found; pass --skip-render for static-only AST output")
		}
		if _, statErr := os.Stat(exporterScript); statErr != nil {
			return nil, fmt.Errorf("StebeLayerExporter script %q not found: %w", exporterScript, statErr)
		}

		cmd := exec.Command(exporterScript, swiftTarget, stagingDir)
		cmd.Env = append(os.Environ(),
			"STEBE_AST_REPORT_PATH="+astPath,
			"STEBE_SKIP_VISUAL_PROOF=1",
		)
		outBytes, execErr := cmd.CombinedOutput()
		res.ExporterInvoked = true
		res.ExporterOutput = string(outBytes)
		if execErr != nil {
			return nil, fmt.Errorf("StebeLayerExporter failed (%s): %w\n%s", exporterScript, execErr, string(outBytes))
		}

		runtimePath := filepath.Join(stagingDir, "derived_runtime_manifest.json")
		rawRuntime, readErr := os.ReadFile(runtimePath)
		if readErr != nil {
			return nil, fmt.Errorf("read derived_runtime_manifest.json: %w", readErr)
		}
		var parsedRuntime analyzer.DerivedRuntimeManifest
		if uErr := json.Unmarshal(rawRuntime, &parsedRuntime); uErr != nil {
			return nil, fmt.Errorf("parse derived_runtime_manifest.json: %w", uErr)
		}
		runtimeManifest = &parsedRuntime
		res.RuntimeManifest = runtimeManifest
	}

	if opts.PreRenderedBoxesDir != "" {
		if copyErr := copyDirectoryContents(opts.PreRenderedBoxesDir, rendersDir); copyErr != nil {
			return nil, fmt.Errorf("copy pre-rendered fixtures: %w", copyErr)
		}
		res.RenderSkipped = false
	}

	// 3. Run headless Chrome PNG contact sheet & Catalyst-vs-HTML pixel parity proof in-process.
	parityByFragment := map[string]visualproof.ScreenParityResult{}
	if !res.RenderSkipped && !opts.SkipVisualProof {
		if _, mErr := os.Stat(filepath.Join(rendersDir, "render_manifest.json")); mErr == nil {
			ctx, cancel := context.WithTimeout(context.Background(), 3*time.Minute)
			parityReport, pErr := visualproof.GenerateVisualProofs(ctx, visualproof.Options{
				RendersDir: rendersDir,
				MaxWorkers: 4,
			})
			cancel()
			if pErr != nil {
				return nil, fmt.Errorf("generate visual proof contact sheet: %w", pErr)
			}
			res.VisualParity = parityReport
			for _, sp := range parityReport.Screens {
				parityByFragment["renders/"+sp.FragmentHtmlPath] = sp
			}
		}
	}

	// 4. Assemble unified Protobuf ApplicationScreenGraph & SampleDataScenarioManifest.
	graph, scenarioManifest := analyzer.AssembleApplicationScreenGraph(
		absAppDir,
		sourceHash,
		buildID,
		nowMs,
		astReport,
		runtimeManifest,
	)

	// 5. Convert *.element_boxes.json -> *.element_boxes.pb and populate RenderedFragments.
	fragmentRefs, boxCount, _, err := collectAndConvertRenderedArtifacts(stagingDir, parityByFragment)
	if err != nil {
		return nil, err
	}
	if !res.RenderSkipped && boxCount == 0 {
		return nil, fmt.Errorf("StebeLayerExporter emitted zero *.element_boxes.json files in %s", rendersDir)
	}
	graph.RenderedFragments = fragmentRefs
	res.InspectedRenderedBoxSets = boxCount

	if res.VisualParity != nil && res.VisualParity.AllScreensContactSheet != "" {
		relSheet := filepath.ToSlash(filepath.Join("renders", res.VisualParity.AllScreensContactSheet))
		graph.AllScreensContactSheetPath = relSheet
		res.ContactSheetPath = filepath.Join(absOutDir, filepath.FromSlash(relSheet))
	}

	// 6. Write binary Protobufs (+ JSON mirrors) and dense plain-text map.txt.
	if err := writeProtoAndJSON(stagingDir, "application_screen_graph", graph); err != nil {
		return nil, err
	}
	if err := writeProtoAndJSON(stagingDir, "sample_data_scenarios", scenarioManifest); err != nil {
		return nil, err
	}
	mapTxt := FormatApplicationGraphMap(graph)
	if err := os.WriteFile(filepath.Join(stagingDir, "map.txt"), []byte(mapTxt), 0o644); err != nil {
		return nil, fmt.Errorf("write map.txt: %w", err)
	}

	// 7. Atomically swap stagingDir into absOutDir and record clean build_status.json.
	if err := atomicSwapPublishedOutput(stagingDir, absOutDir); err != nil {
		return nil, fmt.Errorf("publish artifacts to %q: %w", absOutDir, err)
	}
	writeExternalBuildStatus(absOutDir, ExternalBuildStatusFile{
		Status:          "ok",
		BuildID:         buildID,
		SourceTreeHash:  sourceHash,
		UpdatedAtUnixMs: nowMs,
	})

	res.Graph = graph
	res.ScenarioManifest = scenarioManifest
	res.PublishedSnapshot = true
	return res, nil
}

// buildStebeLangApplicationArtifacts runs the single canonical `.stebe` pipeline:
//   Stage 1: Swift boundary guard + `.proto`/`.textproto` contracts + Blood static & FlowIR model checks
//   Stage 2: `swiftc` simulator `.app` compile + compiled `.stebe` journeys & `Tests/` store checks
//   Stage 3: Native storyboard capture + hard-gating `optical_redline` (`layout.txt` + `layout.png`,
//            both preserved in `--out` even when optical errors fail the build)
//   Publish: Atomic swap preserving `stebe-lang`'s single-source `map.txt` and `app.sig`.
func buildStebeLangApplicationArtifacts(
	opts BuildApplicationOptions,
	absAppDir string,
	absOutDir string,
	stagingDir string,
	rendersDir string,
	sourceHash string,
	buildID string,
	nowMs int64,
) (*BuildApplicationResult, error) {
	work, err := os.MkdirTemp("", "stebe-app-")
	if err != nil {
		return nil, err
	}
	defer os.RemoveAll(work)

	prep, err := stebelang.PrepareApplicationSwift(absAppDir, stagingDir, work)
	if err != nil {
		return nil, err
	}
	swiftTarget := prep.AppSource

	compiledGraph, err := stebelang.DecodeCompiledGraphFile(filepath.Join(stagingDir, "app_graph.pb"))
	if err != nil {
		return nil, fmt.Errorf("decode compiled app_graph.pb: %w", err)
	}

	res := &BuildApplicationResult{
		BuildID:         buildID,
		OutputDirectory: absOutDir,
	}

	allowUnverified := opts.AllowUnverified || os.Getenv("STEBE_ALLOW_UNVERIFIED") == "1"

	// Run simulator product build + compiled journeys/contract tests concurrently with native storyboard capture.
	productErrCh := make(chan error, 1)
	go func() {
		productErrCh <- stebelang.BuildProductAndRunTestsWithOptions(absAppDir, prep, allowUnverified)
	}()

	var renderErr error
	if opts.SkipRender {
		res.RenderSkipped = true
	} else if opts.PreRenderedBoxesDir != "" {
		if copyErr := copyDirectoryContents(opts.PreRenderedBoxesDir, rendersDir); copyErr != nil {
			renderErr = fmt.Errorf("copy pre-rendered fixtures: %w", copyErr)
		}
		res.RenderSkipped = false
	} else {
		storyboardHost := filepath.Join(stagingDir, "StebeStoryboardHost.swift")
		if _, statErr := os.Stat(storyboardHost); statErr != nil {
			altHost := filepath.Join(stagingDir, "swift", "StebeStoryboardHost.swift")
			if _, altErr := os.Stat(altHost); altErr == nil {
				storyboardHost = altHost
			} else {
				renderErr = fmt.Errorf("StebeStoryboardHost.swift not emitted by stebe-lang in %s", stagingDir)
			}
		}

		if renderErr == nil {
			storyboardScript := opts.ExporterScriptPath
			if storyboardScript == "" {
				scriptName := "run_stebe_storyboard.sh"
				if strings.EqualFold(os.Getenv("STEBE_RENDERER"), "simulator") {
					scriptName = "run_stebe_sim_storyboard.sh"
				}
				storyboardScript = analyzer.ResolveRepoScriptPath(absAppDir, filepath.Join("swift", "StebeLayerExporter", scriptName))
			}
			if storyboardScript == "" {
				renderErr = fmt.Errorf("Stebe storyboard script not found; pass --skip-render for static graph output")
			} else if _, statErr := os.Stat(storyboardScript); statErr != nil {
				renderErr = fmt.Errorf("Stebe storyboard script %q not found: %w", storyboardScript, statErr)
			} else {
				cmd := exec.Command(storyboardScript, swiftTarget, storyboardHost, stagingDir)
				outBytes, execErr := cmd.CombinedOutput()
				res.ExporterInvoked = true
				res.ExporterOutput = string(outBytes)
				if execErr != nil {
					renderErr = fmt.Errorf("Stebe storyboard capture failed (%s): %w\n%s", storyboardScript, execErr, string(outBytes))
				}
			}
		}
	}

	productErr := <-productErrCh
	if productErr != nil {
		return nil, productErr
	}
	if renderErr != nil {
		return nil, renderErr
	}

	graph, scenarioManifest := stebelang.BuildScreenGraphFromCompiled(
		compiledGraph,
		absAppDir,
		sourceHash,
		buildID,
		nowMs,
		res.RenderSkipped,
	)

	fragmentRefs, boxCount, boxesBySiteState, err := collectAndConvertRenderedArtifacts(stagingDir, nil)
	if err != nil {
		return nil, err
	}
	if !res.RenderSkipped && boxCount == 0 {
		return nil, fmt.Errorf("Stebe storyboard host emitted zero *.element_boxes.json files in %s", rendersDir)
	}
	stebelang.ReconcileGraphWithRenderedArtifacts(graph, scenarioManifest, fragmentRefs, boxesBySiteState)
	res.InspectedRenderedBoxSets = boxCount

	if !res.RenderSkipped {
		if _, mErr := os.Stat(filepath.Join(rendersDir, "render_manifest.json")); mErr == nil {
			if err := stebelang.InspectLayout(rendersDir, stagingDir); err != nil {
				preserveRedlineArtifacts(stagingDir, absOutDir)
				return nil, fmt.Errorf("%w (diagnostics preserved at %s and %s)",
					err, filepath.Join(absOutDir, "layout.txt"), filepath.Join(absOutDir, "layout.png"))
			}
			graph.AllScreensContactSheetPath = "layout.png"
			res.ContactSheetPath = filepath.Join(absOutDir, "layout.png")
		}
	}

	if err := writeProtoAndJSON(stagingDir, "application_screen_graph", graph); err != nil {
		return nil, err
	}
	if err := writeProtoAndJSON(stagingDir, "sample_data_scenarios", scenarioManifest); err != nil {
		return nil, err
	}

	// Preserve `stebe-lang`'s single-source map.txt without appending contradictory crawler output.
	if _, statErr := os.Stat(filepath.Join(stagingDir, "map.txt")); statErr != nil {
		mapTxt := FormatApplicationGraphMap(graph)
		if err := os.WriteFile(filepath.Join(stagingDir, "map.txt"), []byte(mapTxt), 0o644); err != nil {
			return nil, fmt.Errorf("write map.txt: %w", err)
		}
	}
	if sigInfo, statErr := os.Stat(filepath.Join(stagingDir, "app.sig")); statErr == nil && !sigInfo.IsDir() {
		res.SignatureIndexPath = filepath.Join(absOutDir, "app.sig")
	}

	latest, err := analyzer.ComputeSourceTreeHash(absAppDir)
	if err != nil {
		return nil, err
	}
	if latest != sourceHash {
		return nil, fmt.Errorf("Stebe sources changed during build")
	}

	if err := atomicSwapPublishedOutput(stagingDir, absOutDir); err != nil {
		return nil, fmt.Errorf("publish artifacts to %q: %w", absOutDir, err)
	}
	writeExternalBuildStatus(absOutDir, ExternalBuildStatusFile{
		Status:          "ok",
		BuildID:         buildID,
		SourceTreeHash:  sourceHash,
		UpdatedAtUnixMs: nowMs,
	})

	res.Graph = graph
	res.ScenarioManifest = scenarioManifest
	res.PublishedSnapshot = true
	return res, nil
}

// LoadOrCompileGraphAndAst loads compiled artifacts from `<outDir>` if present and up-to-date,
// otherwise runs SwiftSyntax AST analysis (and merges any existing `derived_runtime_manifest.json`).
func LoadOrCompileGraphAndAst(appDir, explicitOutDir string) (*stebev1.ApplicationScreenGraph, *analyzer.AstAnalysisReport, error) {
	absAppDir, _, _, err := analyzer.InspectTargetInputPath(appDir)
	if err != nil {
		return nil, nil, err
	}
	absOutDir, err := ResolveDefaultOutputDirectory(absAppDir, explicitOutDir)
	if err != nil {
		return nil, nil, err
	}

	currentHash, err := analyzer.ComputeSourceTreeHash(absAppDir)
	if err != nil {
		return nil, nil, err
	}

	pbPath := filepath.Join(absOutDir, "application_screen_graph.pb")
	astPath := filepath.Join(absOutDir, "ast_analysis.json")
	if pbBytes, rErr := os.ReadFile(pbPath); rErr == nil {
		var graph stebev1.ApplicationScreenGraph
		if proto.Unmarshal(pbBytes, &graph) == nil && graph.SourceTreeHash == currentHash {
			if stebelang.IsProject(absAppDir) {
				return &graph, nil, nil
			}
			var astReport *analyzer.AstAnalysisReport
			if astBytes, aErr := os.ReadFile(astPath); aErr == nil {
				var parsedAst analyzer.AstAnalysisReport
				if json.Unmarshal(astBytes, &parsedAst) == nil {
					astReport = &parsedAst
				}
			}
			if astReport == nil {
				astReport, _, _ = analyzer.RunSwiftSyntaxAnalysis(absAppDir, "")
			}
			return &graph, astReport, nil
		}
	}

	if stebelang.IsProject(absAppDir) {
		tmpOut, tErr := os.MkdirTemp("", "stebe-map-compile-")
		if tErr != nil {
			return nil, nil, tErr
		}
		defer os.RemoveAll(tmpOut)
		if rErr := stebelang.Run("build", absAppDir, tmpOut); rErr != nil {
			return nil, nil, rErr
		}
		compiledGraph, dErr := stebelang.DecodeCompiledGraphFile(filepath.Join(tmpOut, "app_graph.pb"))
		if dErr != nil {
			return nil, nil, dErr
		}
		nowMs := time.Now().UnixMilli()
		buildID := fmt.Sprintf("b-%s-%d", currentHash[:8], nowMs%1000000)
		graph, _ := stebelang.BuildScreenGraphFromCompiled(compiledGraph, absAppDir, currentHash, buildID, nowMs, true)
		return graph, nil, nil
	}

	// Fallback: run fresh SwiftSyntax AST pass and merge cached derived_runtime_manifest.json if present.
	astReport, _, err := analyzer.RunSwiftSyntaxAnalysis(absAppDir, "")
	if err != nil {
		return nil, nil, err
	}
	var runtime *analyzer.DerivedRuntimeManifest
	if rtBytes, rErr := os.ReadFile(filepath.Join(absOutDir, "derived_runtime_manifest.json")); rErr == nil {
		var parsedRt analyzer.DerivedRuntimeManifest
		if json.Unmarshal(rtBytes, &parsedRt) == nil {
			runtime = &parsedRt
		}
	}
	nowMs := time.Now().UnixMilli()
	buildID := fmt.Sprintf("b-%s-%d", currentHash[:8], nowMs%1000000)
	graph, _ := analyzer.AssembleApplicationScreenGraph(absAppDir, currentHash, buildID, nowMs, astReport, runtime)
	return graph, astReport, nil
}

func collectAndConvertRenderedArtifacts(
	absStagingDir string,
	parityByFragment map[string]visualproof.ScreenParityResult,
) ([]*stebev1.RenderedScreenFragmentRef, int, map[string]*stebev1.RenderedScreenElementBoxes, error) {
	var boxJSONPaths []string
	fragmentHTMLSet := map[string]string{}

	err := filepath.WalkDir(absStagingDir, func(path string, entry fs.DirEntry, walkErr error) error {
		if walkErr != nil || entry.IsDir() {
			return walkErr
		}
		rel, _ := filepath.Rel(absStagingDir, path)
		rel = filepath.ToSlash(rel)
		if strings.HasSuffix(rel, ".element_boxes.json") {
			boxJSONPaths = append(boxJSONPaths, path)
		} else if strings.HasSuffix(rel, ".fragment.html") {
			stem := strings.TrimSuffix(rel, ".fragment.html")
			fragmentHTMLSet[stem] = rel
		}
		return nil
	})
	if err != nil {
		return nil, 0, nil, fmt.Errorf("scan rendered artifacts: %w", err)
	}
	sort.Strings(boxJSONPaths)

	unmarshaler := protojson.UnmarshalOptions{DiscardUnknown: true}
	var refs []*stebev1.RenderedScreenFragmentRef
	boxesBySiteState := map[string]*stebev1.RenderedScreenElementBoxes{}

	for _, jsonPath := range boxJSONPaths {
		rawJSON, rErr := os.ReadFile(jsonPath)
		if rErr != nil {
			return nil, 0, nil, fmt.Errorf("read %s: %w", jsonPath, rErr)
		}
		var boxes stebev1.RenderedScreenElementBoxes
		if uErr := unmarshaler.Unmarshal(rawJSON, &boxes); uErr != nil {
			return nil, 0, nil, fmt.Errorf("unmarshal %s: %w", filepath.Base(jsonPath), uErr)
		}

		pbPath := strings.TrimSuffix(jsonPath, ".json") + ".pb"
		pbBytes, mErr := proto.Marshal(&boxes)
		if mErr != nil {
			return nil, 0, nil, fmt.Errorf("marshal %s: %w", filepath.Base(pbPath), mErr)
		}
		if wErr := os.WriteFile(pbPath, pbBytes, 0o644); wErr != nil {
			return nil, 0, nil, fmt.Errorf("write %s: %w", filepath.Base(pbPath), wErr)
		}

		relJSON, _ := filepath.Rel(absStagingDir, jsonPath)
		relJSON = filepath.ToSlash(relJSON)
		relPB, _ := filepath.Rel(absStagingDir, pbPath)
		relPB = filepath.ToSlash(relPB)
		stem := strings.TrimSuffix(relJSON, ".element_boxes.json")
		htmlRel := fragmentHTMLSet[stem]
		refPngRel := stem + ".reference.png"
		if _, sErr := os.Stat(filepath.Join(absStagingDir, filepath.FromSlash(refPngRel))); sErr != nil {
			refPngRel = ""
		}

		contentHash := ""
		if htmlRel != "" {
			if rawHTML, hErr := os.ReadFile(filepath.Join(absStagingDir, filepath.FromSlash(htmlRel))); hErr == nil {
				sum := sha256.Sum256(rawHTML)
				contentHash = hex.EncodeToString(sum[:])[:16]
			}
		} else if refPngRel != "" {
			if rawPNG, pErr := os.ReadFile(filepath.Join(absStagingDir, filepath.FromSlash(refPngRel))); pErr == nil {
				sum := sha256.Sum256(rawPNG)
				contentHash = hex.EncodeToString(sum[:])[:16]
			}
		}

		browserPngRel := ""
		diffPct := 0.0
		if p, ok := parityByFragment[htmlRel]; ok && p.ErrorMessage == "" {
			browserPngRel = "renders/" + p.BrowserHtmlPngPath
			diffPct = p.ContentAreaMeanAbsDiffPct
		}

		siteStateKey := boxes.ScreenSiteId + "|" + boxes.StateId
		isBaselineVariant := boxes.DeviceProfileId == "iphone-17-pro" && boxes.Appearance == "light" && (boxes.DynamicTypeSize == "" || boxes.DynamicTypeSize == "default")
		if _, exists := boxesBySiteState[siteStateKey]; !exists || isBaselineVariant {
			boxCopy := boxes
			boxesBySiteState[siteStateKey] = &boxCopy
		}

		refs = append(refs, &stebev1.RenderedScreenFragmentRef{
			ScreenSiteId:       boxes.ScreenSiteId,
			StateId:            boxes.StateId,
			DeviceProfileId:    boxes.DeviceProfileId,
			Appearance:         boxes.Appearance,
			DynamicTypeSize:    boxes.DynamicTypeSize,
			ScenarioId:         boxes.ScenarioId,
			FragmentHtmlPath:   htmlRel,
			ElementBoxesPbPath: relPB,
			BrowserPngPath:     browserPngRel,
			ReferencePngPath:   refPngRel,
			ContentHash:        contentHash,
			ContentDiffPct:     diffPct,
		})
	}

	return refs, len(boxJSONPaths), boxesBySiteState, nil
}

func preserveRedlineArtifacts(stagingDir, absOutDir string) {
	if err := os.MkdirAll(absOutDir, 0o755); err != nil {
		return
	}
	for _, name := range []string{"layout.txt", "layout.png"} {
		src := filepath.Join(stagingDir, name)
		data, err := os.ReadFile(src)
		if err != nil {
			continue
		}
		_ = os.WriteFile(filepath.Join(absOutDir, name), data, 0o644)
	}
}

func atomicSwapPublishedOutput(stagingDir, absOutDir string) error {
	backupDir := ""
	if _, err := os.Stat(absOutDir); err == nil {
		backupDir = absOutDir + fmt.Sprintf(".prev-%d", time.Now().UnixNano())
		if err := os.Rename(absOutDir, backupDir); err != nil {
			return fmt.Errorf("move previous snapshot aside: %w", err)
		}
	}
	if err := os.Rename(stagingDir, absOutDir); err != nil {
		if backupDir != "" {
			_ = os.Rename(backupDir, absOutDir)
		}
		return fmt.Errorf("swap staging dir into %q: %w", absOutDir, err)
	}
	if backupDir != "" {
		_ = os.RemoveAll(backupDir)
	}
	return nil
}

func copyDirectoryContents(srcDir, dstDir string) error {
	return filepath.WalkDir(srcDir, func(path string, entry fs.DirEntry, walkErr error) error {
		if walkErr != nil {
			return walkErr
		}
		rel, err := filepath.Rel(srcDir, path)
		if err != nil || rel == "." {
			return err
		}
		target := filepath.Join(dstDir, rel)
		if entry.IsDir() {
			return os.MkdirAll(target, 0o755)
		}
		data, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		if err := os.MkdirAll(filepath.Dir(target), 0o755); err != nil {
			return err
		}
		return os.WriteFile(target, data, 0o644)
	})
}

func writeProtoAndJSON(outDir, baseName string, msg proto.Message) error {
	pbBytes, err := proto.Marshal(msg)
	if err != nil {
		return fmt.Errorf("marshal %s.pb: %w", baseName, err)
	}
	if err := os.WriteFile(filepath.Join(outDir, baseName+".pb"), pbBytes, 0o644); err != nil {
		return fmt.Errorf("write %s.pb: %w", baseName, err)
	}
	jsonBytes, err := protojson.MarshalOptions{
		Multiline:       true,
		Indent:          "  ",
		EmitUnpopulated: false,
	}.Marshal(msg)
	if err != nil {
		return fmt.Errorf("marshal %s.json: %w", baseName, err)
	}
	if err := os.WriteFile(filepath.Join(outDir, baseName+".json"), append(jsonBytes, '\n'), 0o644); err != nil {
		return fmt.Errorf("write %s.json: %w", baseName, err)
	}
	return nil
}

// FormatApplicationGraphMap renders a dense plain-text screen, state, flow, component-reuse,
// and unverified-boundary map for coding agents (`stebe map` and `<outDir>/map.txt`).
func FormatApplicationGraphMap(graph *stebev1.ApplicationScreenGraph) string {
	var b strings.Builder

	mountedCount := 0
	staticUnreachedCount := 0
	totalStates := 0
	for _, s := range graph.ScreenSites {
		if s.PresentationKind == "static_unreached" {
			staticUnreachedCount++
		} else {
			mountedCount++
		}
		totalStates += len(s.StackedStates)
	}
	sharedComps := 0
	for _, c := range graph.ReusableComponents {
		if c.IsSharedAcrossScreens {
			sharedComps++
		}
	}

	lockTag := ""
	if graph.LockedAppearance != "" {
		lockTag = fmt.Sprintf(" | locked_appearance=%s", graph.LockedAppearance)
	}
	fmt.Fprintf(&b, "APP %s (%s) | build=%s | backend=%s | coverage=%s%s\n",
		graph.AppDisplayName, graph.AppIdentifier, graph.BuildId, graph.RenderBackend, formatCoverageLabel(graph.OverallCoverageStatus), lockTag)
	fmt.Fprintf(&b, "SUMMARY mounted_screens=%d unmounted_source_screens=%d states=%d edges=%d flows=%d ast_branches=%d/%d shared_components=%d/%d unverified_sites=%d fragments=%d\n",
		mountedCount, staticUnreachedCount, totalStates, len(graph.TransitionEdges), len(graph.NamedFlows),
		graph.ExecutedViewBranchCount, graph.TotalViewBranchCount,
		sharedComps, len(graph.ReusableComponents), len(graph.UnverifiedSites), len(graph.RenderedFragments))
	if graph.AllScreensContactSheetPath != "" {
		fmt.Fprintf(&b, "CONTACT_SHEET %s\n", graph.AllScreensContactSheetPath)
	}

	if len(graph.NamedFlows) > 0 {
		b.WriteString("\nFLOWS\n")
		for _, f := range graph.NamedFlows {
			fmt.Fprintf(&b, "  - %s (%q) [%s]: %s\n",
				f.FlowId, f.DisplayTitle, formatCoverageLabel(f.CoverageStatus), strings.Join(f.OrderedScreenSiteIds, " -> "))
		}
	}

	sitesByRegion := map[string][]*stebev1.ScreenSiteDefinition{}
	for _, s := range graph.ScreenSites {
		sitesByRegion[s.RegionId] = append(sitesByRegion[s.RegionId], s)
	}

	b.WriteString("\nREGIONS & SCREENS\n")
	for _, reg := range graph.Regions {
		fmt.Fprintf(&b, "  [%s] %s (%s)\n", reg.RegionId, reg.DisplayTitle, reg.RegionKind)
		for _, site := range sitesByRegion[reg.RegionId] {
			loc := ""
			if site.SourceLocation != nil && site.SourceLocation.RelativeFilePath != "" {
				loc = fmt.Sprintf(" @ %s:%d", site.SourceLocation.RelativeFilePath, site.SourceLocation.StartLine)
			}
			var stateLabels []string
			for _, st := range site.StackedStates {
				if st.CallerScreenSiteId != "" {
					stateLabels = append(stateLabels, fmt.Sprintf("%s(caller=%s)", st.StateId, st.CallerScreenSiteId))
				} else {
					stateLabels = append(stateLabels, st.StateId)
				}
			}
			callers := ""
			if len(site.CallerScreenSiteIds) > 0 {
				callers = fmt.Sprintf(" callers=[%s]", strings.Join(site.CallerScreenSiteIds, ", "))
			}
			unvTag := ""
			if len(site.UnverifiedSites) > 0 {
				var tags []string
				for _, u := range site.UnverifiedSites {
					tags = append(tags, u.UnverifiedKind+":"+u.ControlLabel)
				}
				unvTag = fmt.Sprintf(" unverified=[%s]", strings.Join(tags, "; "))
			}
			fmt.Fprintf(&b, "    - %s (%s, %s)%s states=[%s] coverage=%s%s%s\n",
				site.ScreenSiteId, site.SwiftTypeName, site.PresentationKind, loc,
				strings.Join(stateLabels, ", "), formatCoverageLabel(site.CoverageStatus), callers, unvTag)
		}
	}

	if len(graph.TransitionEdges) > 0 {
		b.WriteString("\nTRANSITIONS\n")
		for _, e := range graph.TransitionEdges {
			var tags []string
			tags = append(tags, formatTransitionKind(e.TransitionKind))
			if e.ModelDeltaSummary != "" {
				tags = append(tags, "delta: "+e.ModelDeltaSummary)
			}
			if e.FoldedHomogeneousItemCount > 0 {
				tags = append(tags, fmt.Sprintf("folded:+%d", e.FoldedHomogeneousItemCount))
			}
			if e.RequiresScroll {
				tags = append(tags, "below-fold")
			}
			if e.VerificationSource == "static_ast_only" {
				tags = append(tags, "UNVERIFIED_STATIC_AST")
			}
			if e.IsCycleBackEdge {
				tags = append(tags, "cycle")
			}
			fmt.Fprintf(&b, "  %s#%s --[%s | %s]--> %s#%s\n",
				e.SourceScreenSiteId, e.SourceStateId, e.HumanLabel, strings.Join(tags, " | "),
				e.TargetScreenSiteId, e.TargetStateId)
		}
	}

	var sharedList []*stebev1.ReusableComponentUsageRecord
	for _, c := range graph.ReusableComponents {
		if len(c.UsedInScreenSiteIds) >= 2 {
			sharedList = append(sharedList, c)
		}
	}
	sort.Slice(sharedList, func(i, j int) bool {
		if len(sharedList[i].UsedInScreenSiteIds) != len(sharedList[j].UsedInScreenSiteIds) {
			return len(sharedList[i].UsedInScreenSiteIds) > len(sharedList[j].UsedInScreenSiteIds)
		}
		return sharedList[i].ComponentName < sharedList[j].ComponentName
	})

	if len(sharedList) > 0 {
		b.WriteString("\nSHARED COMPONENTS (>= 2 SCREENS)\n")
		for _, c := range sharedList {
			loc := ""
			if c.DefinitionLocation != nil && c.DefinitionLocation.RelativeFilePath != "" {
				loc = fmt.Sprintf(" (%s:%d)", c.DefinitionLocation.RelativeFilePath, c.DefinitionLocation.StartLine)
			}
			fmt.Fprintf(&b, "  - %s%s -> %d screens [%s] | %d flows [%s]\n",
				c.ComponentName, loc,
				len(c.UsedInScreenSiteIds), strings.Join(c.UsedInScreenSiteIds, ", "),
				len(c.UsedInFlowIds), strings.Join(c.UsedInFlowIds, ", "))
		}
	}

	if len(graph.UnverifiedSites) > 0 {
		b.WriteString("\nUNVERIFIED & UNMOUNTED BOUNDARIES\n")
		for _, u := range graph.UnverifiedSites {
			loc := ""
			if u.SourceLocation != nil && u.SourceLocation.RelativeFilePath != "" {
				loc = fmt.Sprintf(" (%s:%d)", u.SourceLocation.RelativeFilePath, u.SourceLocation.StartLine)
			}
			fmt.Fprintf(&b, "  - [%s] %s | %s%s: %s\n",
				u.UnverifiedKind, u.ScreenSiteId, u.ControlLabel, loc, u.Reason)
		}
	}

	return b.String()
}

// FormatImpactReport renders the honest blast-radius report for `stebe impact`.
func FormatImpactReport(impact *analyzer.SymbolBlastRadiusReport) string {
	var b strings.Builder
	loc := ""
	if impact.DefinitionLocation != nil && impact.DefinitionLocation.RelativeFilePath != "" {
		loc = fmt.Sprintf(" @ %s:%d", impact.DefinitionLocation.RelativeFilePath, impact.DefinitionLocation.StartLine)
	}
	fmt.Fprintf(&b, "IMPACT %q | kind=%s%s | verification=%s\n",
		impact.TargetSymbol, impact.MatchedKind, loc, impact.VerificationStatus)

	if impact.VerificationStatus == "unknown_symbol" {
		for _, n := range impact.UnverifiedNotes {
			fmt.Fprintf(&b, "  %s\n", n)
		}
		return b.String()
	}

	if len(impact.AffectedComponents) > 0 {
		fmt.Fprintf(&b, "  Affected reusable components (%d): %s\n",
			len(impact.AffectedComponents), strings.Join(impact.AffectedComponents, ", "))
	}

	fmt.Fprintf(&b, "  Affected screen sites (%d):\n", len(impact.AffectedScreenSites))
	for _, s := range impact.AffectedScreenSites {
		callerInfo := ""
		if len(s.CallerScreenSiteIds) > 0 {
			callerInfo = fmt.Sprintf(" callers=[%s]", strings.Join(s.CallerScreenSiteIds, ", "))
		}
		fmt.Fprintf(&b, "    - %s (%s, %s) [%s]%s\n",
			s.ScreenSiteId, s.SwiftTypeName, s.PresentationKind, formatCoverageLabel(s.CoverageStatus), callerInfo)
	}

	fmt.Fprintf(&b, "  Affected user flows (%d):\n", len(impact.AffectedFlows))
	for _, f := range impact.AffectedFlows {
		fmt.Fprintf(&b, "    - %s (%s) [%s]\n", f.FlowId, f.DisplayTitle, formatCoverageLabel(f.CoverageStatus))
	}

	if len(impact.UnverifiedNotes) > 0 {
		fmt.Fprintf(&b, "  Explicit unverified / unknown boundaries (%d):\n", len(impact.UnverifiedNotes))
		for _, n := range impact.UnverifiedNotes {
			fmt.Fprintf(&b, "    ! %s\n", n)
		}
	}

	return b.String()
}

func formatCoverageLabel(cov stebev1.GraphCoverageStatus) string {
	switch cov {
	case stebev1.GraphCoverageStatus_GRAPH_COVERAGE_STATUS_EXHAUSTIVELY_CHECKED:
		return "ExhaustivelyChecked"
	case stebev1.GraphCoverageStatus_GRAPH_COVERAGE_STATUS_PARTIALLY_CHECKED_WITHIN_LIMIT:
		return "PartiallyCheckedWithinLimit"
	case stebev1.GraphCoverageStatus_GRAPH_COVERAGE_STATUS_UNVERIFIED:
		return "PartiallyVerifiedWithUnverifiedControls"
	default:
		return "DeclaredInSourceCodeOnly"
	}
}

func formatTransitionKind(kind stebev1.NavigationTransitionKind) string {
	switch kind {
	case stebev1.NavigationTransitionKind_NAVIGATION_TRANSITION_KIND_PUSH:
		return "Push"
	case stebev1.NavigationTransitionKind_NAVIGATION_TRANSITION_KIND_REPLACE:
		return "Replace"
	case stebev1.NavigationTransitionKind_NAVIGATION_TRANSITION_KIND_SHEET:
		return "Sheet"
	case stebev1.NavigationTransitionKind_NAVIGATION_TRANSITION_KIND_POPOVER:
		return "Popover"
	case stebev1.NavigationTransitionKind_NAVIGATION_TRANSITION_KIND_DISMISS:
		return "Dismiss"
	case stebev1.NavigationTransitionKind_NAVIGATION_TRANSITION_KIND_TAB_SWITCH:
		return "TabSwitch"
	case stebev1.NavigationTransitionKind_NAVIGATION_TRANSITION_KIND_WITHIN_SCREEN_STATE_CHANGE:
		return "WithinScreenState"
	default:
		return "Transition"
	}
}
