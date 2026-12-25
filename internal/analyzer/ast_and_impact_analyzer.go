// Package analyzer bridges SwiftSyntax AST extraction + MountedGraphExplorer runtime truth into
// `stebev1.ApplicationScreenGraph` and computes honest blast-radius impact (`stebe impact`),
// explicitly reporting `unknown` and `unverified` dependencies rather than guessing or reporting zero.
package analyzer

import (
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
	"unicode"

	stebeassets "github.com/joshp123/stebe"
	"github.com/joshp123/stebe/gen/go/stebev1"
)

// StebeTargetConfig describes an optional `<appDir>/stebe_target.json` multi-module target.
type StebeTargetConfig struct {
	XcodeProject          string              `json:"xcodeProject"`
	XcodeProjectFilePath  string              `json:"xcodeProjectFilePath"`
	BaseSourceDirectory   string              `json:"baseSourceDirectory"`
	HostSwiftVersion      string              `json:"hostSwiftVersion"`
	HostPackageName       string              `json:"hostPackageName"`
	ExcludeSubstrings     []string            `json:"excludeSubstrings"`
	HostSourceDirectories []string            `json:"hostSourceDirectories"`
	AstSourceDirectories  []string            `json:"astSourceDirectories"`
	Modules               []StebeTargetModule `json:"modules"`
	AssetCatalogs         []string            `json:"assetCatalogs"`
}

type StebeTargetModule struct {
	Name              string   `json:"name"`
	PackageName       string   `json:"packageName"`
	SourceDirectories []string `json:"sourceDirectories"`
	ExcludeSubstrings []string `json:"excludeSubstrings"`
}

// SwiftSyntaxAnalyzer JSON output records.

type AstSourceLocation struct {
	RelativeFilePath string `json:"relativeFilePath"`
	StartLine        uint32 `json:"startLine"`
	StartColumn      uint32 `json:"startColumn"`
	EndLine          uint32 `json:"endLine"`
	EndColumn        uint32 `json:"endColumn"`
}

func (loc AstSourceLocation) ToProto() *stebev1.SourceCodeLocation {
	return &stebev1.SourceCodeLocation{
		RelativeFilePath: loc.RelativeFilePath,
		StartLine:        loc.StartLine,
		StartColumn:      loc.StartColumn,
		EndLine:          loc.EndLine,
		EndColumn:        loc.EndColumn,
	}
}

type AstStaticPresentation struct {
	Kind               string            `json:"kind"`
	TargetViewTypeName string            `json:"targetViewTypeName"`
	LabelExpr          string            `json:"labelExpr"`
	Location           AstSourceLocation `json:"location"`
}

type AstUnverifiedConstruct struct {
	Kind     string            `json:"kind"`
	Label    string            `json:"label"`
	Reason   string            `json:"reason"`
	Location AstSourceLocation `json:"location"`
}

type AstViewAnalysis struct {
	TypeName                   string                   `json:"typeName"`
	Classification             string                   `json:"classification"`
	Location                   AstSourceLocation        `json:"location"`
	ReferencedTypeNames        []string                 `json:"referencedTypeNames"`
	ReferencedIdentifiers      []string                 `json:"referencedIdentifiers"`
	TransitiveComponents       []string                 `json:"transitiveComponents"`
	DirectCopySymbols          []string                 `json:"directCopySymbols"`
	TransitiveCopySymbols      []string                 `json:"transitiveCopySymbols"`
	DirectDesignTokens         []string                 `json:"directDesignTokens"`
	TransitiveDesignTokens     []string                 `json:"transitiveDesignTokens"`
	DirectUiStringLiterals     []string                 `json:"directUiStringLiterals"`
	StaticPresentations        []AstStaticPresentation  `json:"staticPresentations"`
	UnverifiedConstructs       []AstUnverifiedConstruct `json:"unverifiedConstructs"`
	UnresolvedSymbolReferences []string                 `json:"unresolvedSymbolReferences"`
}

type AstCopyDefinition struct {
	Symbol      string            `json:"symbol"`
	PreviewText string            `json:"previewText"`
	Location    AstSourceLocation `json:"location"`
}

type AstDesignTokenDefinition struct {
	Axis      string            `json:"axis"`
	TokenName string            `json:"tokenName"`
	Location  AstSourceLocation `json:"location"`
}

type AstGeneralSymbol struct {
	SymbolName            string            `json:"symbolName"`
	SymbolKind            string            `json:"symbolKind"`
	Location              AstSourceLocation `json:"location"`
	ReferencedIdentifiers []string          `json:"referencedIdentifiers"`
}

type AstViewBranch struct {
	BranchID          string            `json:"branchId"`
	EnclosingViewType string            `json:"enclosingViewType"`
	BranchKind        string            `json:"branchKind"`
	ConditionSummary  string            `json:"conditionSummary"`
	Location          AstSourceLocation `json:"location"`
}

type AstAnalysisReport struct {
	AnalyzedFileCount int                        `json:"analyzedFileCount"`
	AppStructName     string                     `json:"appStructName"`
	LockedColorScheme string                     `json:"lockedColorScheme"`
	Views             []AstViewAnalysis          `json:"views"`
	Branches          []AstViewBranch            `json:"branches"`
	CopyDefinitions   []AstCopyDefinition        `json:"copyDefinitions"`
	DesignTokens      []AstDesignTokenDefinition `json:"designTokens"`
	GeneralSymbols    []AstGeneralSymbol         `json:"generalSymbols"`
}

// DerivedRuntimeManifest mirrors `DerivedRuntimeApplicationManifest` emitted by `MountedGraphExplorer.swift`.

type RuntimeRectRecord struct {
	X      float64 `json:"x"`
	Y      float64 `json:"y"`
	Width  float64 `json:"width"`
	Height float64 `json:"height"`
}

func (r *RuntimeRectRecord) ToProto() *stebev1.RectPoints {
	if r == nil {
		return nil
	}
	return &stebev1.RectPoints{X: r.X, Y: r.Y, Width: r.Width, Height: r.Height}
}

type RuntimeUnverifiedSiteRecord struct {
	UnverifiedID     string             `json:"unverifiedId"`
	ScreenSiteID     string             `json:"screenSiteId"`
	StateID          string             `json:"stateId"`
	UnverifiedKind   string             `json:"unverifiedKind"`
	ControlLabel     string             `json:"controlLabel"`
	Reason           string             `json:"reason"`
	RelativeFilePath string             `json:"relativeFilePath"`
	StartLine        uint32             `json:"startLine"`
	FramePt          *RuntimeRectRecord `json:"framePt"`
}

type RuntimeStackedStateRecord struct {
	StateID                        string   `json:"stateId"`
	DisplayTitle                   string   `json:"displayTitle"`
	StateGroup                     string   `json:"stateGroup"`
	IsDefaultState                 bool     `json:"isDefaultState"`
	CallerScreenSiteID             string   `json:"callerScreenSiteId"`
	ScenarioID                     string   `json:"scenarioId"`
	ModelStateSummary              string   `json:"modelStateSummary"`
	BehaviouralHash                string   `json:"behaviouralHash"`
	VisualGroupKey                 string   `json:"visualGroupKey"`
	HasSameVisualDifferentNextAct  bool     `json:"hasSameVisualDifferentNextAction"`
	DistinctNextActionDescriptions []string `json:"distinctNextActionDescriptions"`
}

type RuntimeScreenSiteRecord struct {
	ScreenSiteID        string                      `json:"screenSiteId"`
	DisplayTitle        string                      `json:"displayTitle"`
	RegionID            string                      `json:"regionId"`
	SwiftTypeName       string                      `json:"swiftTypeName"`
	PresentationKind    string                      `json:"presentationKind"`
	CallerScreenSiteIDs []string                    `json:"callerScreenSiteIds"`
	StackedStates       []RuntimeStackedStateRecord `json:"stackedStates"`
	CoverageStatus      string                      `json:"coverageStatus"`
}

type RuntimeTransitionEdgeRecord struct {
	EdgeID                     string            `json:"edgeId"`
	ScenarioID                 string            `json:"scenarioId"`
	SourceScreenSiteID         string            `json:"sourceScreenSiteId"`
	SourceStateID              string            `json:"sourceStateId"`
	TriggerNodeID              string            `json:"triggerNodeId"`
	TriggerFramePt             RuntimeRectRecord `json:"triggerFramePt"`
	TargetScreenSiteID         string            `json:"targetScreenSiteId"`
	TargetStateID              string            `json:"targetStateId"`
	ActionName                 string            `json:"actionName"`
	HumanLabel                 string            `json:"humanLabel"`
	TransitionKind             string            `json:"transitionKind"`
	ModelDeltaSummary          string            `json:"modelDeltaSummary"`
	RequiresScroll             bool              `json:"requiresScroll"`
	IsCycleBackEdge            bool              `json:"isCycleBackEdge"`
	FlowIDs                    []string          `json:"flowIds"`
	CoverageStatus             string            `json:"coverageStatus"`
	VerificationSource         string            `json:"verificationSource"`
	FoldedHomogeneousItemCount uint32            `json:"foldedHomogeneousItemCount"`
}

type RuntimeRegionRecord struct {
	RegionID          string   `json:"regionId"`
	DisplayTitle      string   `json:"displayTitle"`
	RegionKind        string   `json:"regionKind"`
	RootScreenSiteIDs []string `json:"rootScreenSiteIds"`
}

type RuntimeNamedFlowRecord struct {
	FlowID               string   `json:"flowId"`
	DisplayTitle         string   `json:"displayTitle"`
	EntryScreenSiteID    string   `json:"entryScreenSiteId"`
	OrderedScreenSiteIDs []string `json:"orderedScreenSiteIds"`
	EdgeIDs              []string `json:"edgeIds"`
	CoverageStatus       string   `json:"coverageStatus"`
}

type RuntimeScenarioRecord struct {
	ScenarioID         string `json:"scenarioId"`
	DisplayTitle       string `json:"displayTitle"`
	DescriptionText    string `json:"descriptionText"`
	PinnedClockISO8601 string `json:"pinnedClockISO8601"`
}

type DerivedRuntimeManifest struct {
	SchemaVersion       int                           `json:"schemaVersion"`
	AppIdentifier       string                        `json:"appIdentifier"`
	AppDisplayName      string                        `json:"appDisplayName"`
	DefaultScenarioID   string                        `json:"defaultScenarioId"`
	LockedAppearance    string                        `json:"lockedAppearance"`
	HitExplorationLimit bool                          `json:"hitExplorationLimit"`
	ExecutedBranchIDs   []string                      `json:"executedBranchIds"`
	Regions             []RuntimeRegionRecord         `json:"regions"`
	ScreenSites         []RuntimeScreenSiteRecord     `json:"screenSites"`
	TransitionEdges     []RuntimeTransitionEdgeRecord `json:"transitionEdges"`
	NamedFlows          []RuntimeNamedFlowRecord      `json:"namedFlows"`
	Scenarios           []RuntimeScenarioRecord       `json:"scenarios"`
	UnverifiedSites     []RuntimeUnverifiedSiteRecord `json:"unverifiedSites"`
}

// LoadTargetConfig loads `<appDir>/stebe_target.json` if present.
func LoadTargetConfig(absAppDir string) (*StebeTargetConfig, error) {
	cfgPath := filepath.Join(absAppDir, "stebe_target.json")
	raw, err := os.ReadFile(cfgPath)
	if os.IsNotExist(err) {
		return nil, nil
	}
	if err != nil {
		return nil, fmt.Errorf("read stebe_target.json: %w", err)
	}
	var cfg StebeTargetConfig
	if err := json.Unmarshal(raw, &cfg); err != nil {
		return nil, fmt.Errorf("parse stebe_target.json: %w", err)
	}
	return &cfg, nil
}

// InspectTargetInputPath classifies an application directory or Xcode project path
// (supporting `.xcodeproj`, `.xcodeproj/project.xcproj`, `.xcodeproj/project.pbxproj`, and standalone `.xcproj`).
func InspectTargetInputPath(rawPath string) (absTarget string, isProjectTarget bool, projectParentDir string, err error) {
	abs, err := filepath.Abs(rawPath)
	if err != nil {
		return "", false, "", err
	}
	base := filepath.Base(abs)
	parent := filepath.Dir(abs)
	if (base == "project.xcproj" || base == "project.pbxproj") && strings.HasSuffix(parent, ".xcodeproj") {
		return abs, true, filepath.Dir(parent), nil
	}
	if strings.HasSuffix(abs, ".xcodeproj") || strings.HasSuffix(abs, ".xcproj") || base == "project.pbxproj" {
		return abs, true, parent, nil
	}
	return abs, false, abs, nil
}

// ResolveApplicationSwiftDirectories returns the base source directory, exclusion substrings,
// and ordered Swift source directories belonging to the application (resolving `.xcodeproj` and `project.xcproj` targets automatically).
func ResolveApplicationSwiftDirectories(absAppDir string) (baseDir string, excludes []string, dirs []string, err error) {
	normTarget, isProjTarget, projParentDir, nErr := InspectTargetInputPath(absAppDir)
	if nErr == nil {
		absAppDir = normTarget
	}
	baseDir = absAppDir
	if isProjTarget {
		baseDir = projParentDir
	}
	seen := map[string]bool{}
	addDir := func(d string) {
		if d == "" {
			return
		}
		if strings.HasPrefix(d, "~/") {
			if home, hErr := os.UserHomeDir(); hErr == nil {
				d = filepath.Join(home, d[2:])
			}
		}
		if abs, aErr := filepath.Abs(d); aErr == nil {
			d = abs
		}
		if !seen[d] {
			if info, sErr := os.Stat(d); sErr == nil && info.IsDir() {
				seen[d] = true
				dirs = append(dirs, d)
			}
		}
	}

	// Prefer `resolve_xcode_target.py` whenever available so `.xcodeproj` / `project.xcproj` targets and `stebe_target.json` resolve identically.
	resolverScript := ResolveRepoScriptPath(baseDir, filepath.Join("swift", "StebeLayerExporter", "resolve_xcode_target.py"))
	if resolverScript != "" {
		cmd := exec.Command("python3", resolverScript, absAppDir)
		out, rErr := cmd.Output()
		if rErr != nil {
			if isProjTarget {
				if ee, ok := rErr.(*exec.ExitError); ok && len(ee.Stderr) > 0 {
					return "", nil, nil, fmt.Errorf("resolve Xcode target %s: %s", absAppDir, strings.TrimSpace(string(ee.Stderr)))
				}
				return "", nil, nil, fmt.Errorf("resolve Xcode target %s: %w", absAppDir, rErr)
			}
		} else {
			var resolved StebeTargetConfig
			if json.Unmarshal(out, &resolved) == nil {
				if resolved.BaseSourceDirectory != "" {
					if absBase, bErr := filepath.Abs(resolved.BaseSourceDirectory); bErr == nil {
						baseDir = absBase
					}
				}
				excludes = append(excludes, resolved.ExcludeSubstrings...)
				for _, m := range resolved.Modules {
					for _, sd := range m.SourceDirectories {
						addDir(sd)
					}
				}
				for _, hd := range resolved.HostSourceDirectories {
					addDir(hd)
				}
				for _, ad := range resolved.AstSourceDirectories {
					addDir(ad)
				}
				if !isProjTarget {
					addDir(absAppDir)
				}
				return baseDir, excludes, dirs, nil
			}
		}
	}

	cfg, err := LoadTargetConfig(baseDir)
	if err != nil {
		return "", nil, nil, err
	}
	if cfg != nil {
		if cfg.BaseSourceDirectory != "" {
			if absBase, bErr := filepath.Abs(cfg.BaseSourceDirectory); bErr == nil {
				baseDir = absBase
			}
		}
		excludes = append(excludes, cfg.ExcludeSubstrings...)
		for _, m := range cfg.Modules {
			for _, sd := range m.SourceDirectories {
				addDir(sd)
			}
		}
		for _, hd := range cfg.HostSourceDirectories {
			addDir(hd)
		}
	}
	if !isProjTarget {
		addDir(absAppDir)
	}
	return baseDir, excludes, dirs, nil
}

// ComputeSourceTreeHash hashes all `.swift`, `stebe_target.json`, and Xcode project files across the application directories.
func ComputeSourceTreeHash(absAppDir string) (string, error) {
	normTarget, isProjTarget, projParentDir, nErr := InspectTargetInputPath(absAppDir)
	if nErr == nil {
		absAppDir = normTarget
	}
	baseDir, excludes, dirs, err := ResolveApplicationSwiftDirectories(absAppDir)
	if err != nil {
		return "", err
	}
	fileSet := map[string]bool{}
	addFile := func(p string) {
		if p == "" {
			return
		}
		if info, sErr := os.Stat(p); sErr == nil && !info.IsDir() {
			fileSet[p] = true
		}
	}
	for _, dir := range dirs {
		walkErr := filepath.WalkDir(dir, func(path string, entry fs.DirEntry, wErr error) error {
			if wErr != nil {
				return wErr
			}
			if entry.IsDir() {
				if entry.Name() == ".build" || entry.Name() == ".stebe-out" || strings.HasPrefix(entry.Name(), ".stebe-stage-") {
					return filepath.SkipDir
				}
				return nil
			}
			ext := filepath.Ext(path)
			name := entry.Name()
			if ext != ".swift" && ext != ".stebe" && ext != ".proto" && ext != ".textproto" && name != "stebe_target.json" && name != "project.pbxproj" && name != "project.xcproj" && ext != ".xcproj" {
				return nil
			}
			for _, ex := range excludes {
				if ex != "" && strings.Contains(path, ex) {
					return nil
				}
			}
			fileSet[path] = true
			return nil
		})
		if walkErr != nil {
			return "", walkErr
		}
	}
	if isProjTarget {
		addFile(absAppDir)
		addFile(filepath.Join(absAppDir, "project.xcproj"))
		addFile(filepath.Join(absAppDir, "project.pbxproj"))
		if entries, rErr := os.ReadDir(projParentDir); rErr == nil {
			for _, e := range entries {
				if !e.IsDir() && (filepath.Ext(e.Name()) == ".swift" || e.Name() == "stebe_target.json") {
					addFile(filepath.Join(projParentDir, e.Name()))
				}
			}
		}
	} else if baseDir != "" {
		if matches, gErr := filepath.Glob(filepath.Join(baseDir, "*.xcodeproj", "project.*proj")); gErr == nil {
			for _, m := range matches {
				addFile(m)
			}
		}
		if matches, gErr := filepath.Glob(filepath.Join(baseDir, "*.xcproj")); gErr == nil {
			for _, m := range matches {
				addFile(m)
			}
		}
	}
	files := make([]string, 0, len(fileSet))
	for f := range fileSet {
		files = append(files, f)
	}
	sort.Strings(files)
	h := sha256.New()
	for _, f := range files {
		raw, rErr := os.ReadFile(f)
		if rErr != nil {
			return "", rErr
		}
		h.Write([]byte(f))
		h.Write([]byte{0})
		h.Write(raw)
		h.Write([]byte{0})
	}
	return hex.EncodeToString(h.Sum(nil))[:16], nil
}

// HasScenarioConformer checks whether `<appDir>` contains a `StebeApplicationScenarios` implementation.
func HasScenarioConformer(absAppDir string) bool {
	found := false
	_ = filepath.WalkDir(absAppDir, func(path string, entry fs.DirEntry, err error) error {
		if err != nil || found {
			return nil
		}
		if entry.IsDir() {
			if entry.Name() == ".build" || entry.Name() == ".stebe-out" {
				return filepath.SkipDir
			}
			return nil
		}
		if filepath.Ext(path) == ".swift" {
			if raw, rErr := os.ReadFile(path); rErr == nil && strings.Contains(string(raw), "StebeApplicationScenarios") {
				found = true
			}
		}
		return nil
	})
	return found
}

// RunSwiftSyntaxAnalysis runs `swift/SwiftSyntaxAnalyzer/run_analyzer.sh` over the application's Swift sources.
func RunSwiftSyntaxAnalysis(absAppDir, analyzerScriptPath string) (*AstAnalysisReport, []byte, error) {
	if analyzerScriptPath == "" {
		analyzerScriptPath = ResolveRepoScriptPath(absAppDir, filepath.Join("swift", "SwiftSyntaxAnalyzer", "run_analyzer.sh"))
	}
	if analyzerScriptPath == "" {
		return nil, nil, fmt.Errorf("SwiftSyntaxAnalyzer script (swift/SwiftSyntaxAnalyzer/run_analyzer.sh) not found")
	}

	baseDir, excludes, dirs, err := ResolveApplicationSwiftDirectories(absAppDir)
	if err != nil {
		return nil, nil, err
	}

	args := []string{"--base", baseDir}
	for _, ex := range excludes {
		if ex != "" {
			args = append(args, "--exclude", ex)
		}
	}
	args = append(args, dirs...)

	cmd := exec.Command(analyzerScriptPath, args...)
	outBytes, err := cmd.Output()
	if err != nil {
		if ee, ok := err.(*exec.ExitError); ok {
			return nil, nil, fmt.Errorf("SwiftSyntaxAnalyzer failed: %w\n%s", err, string(ee.Stderr))
		}
		return nil, nil, fmt.Errorf("SwiftSyntaxAnalyzer failed: %w", err)
	}

	var report AstAnalysisReport
	if err := json.Unmarshal(outBytes, &report); err != nil {
		return nil, nil, fmt.Errorf("decode SwiftSyntaxAnalyzer JSON: %w", err)
	}
	return &report, outBytes, nil
}

// ResolveRepoScriptPath walks upward from cwd and absAppDir to find a repo-relative script.
func ResolveRepoScriptPath(absAppDir, relTarget string) string {
	var candidates []string
	if cwd, err := os.Getwd(); err == nil {
		dir := cwd
		for i := 0; i < 6; i++ {
			candidates = append(candidates, filepath.Join(dir, relTarget))
			parent := filepath.Dir(dir)
			if parent == dir {
				break
			}
			dir = parent
		}
	}
	dir := absAppDir
	for i := 0; i < 6; i++ {
		candidates = append(candidates, filepath.Join(dir, relTarget))
		parent := filepath.Dir(dir)
		if parent == dir {
			break
		}
		dir = parent
	}
	for _, c := range candidates {
		if info, err := os.Stat(c); err == nil && !info.IsDir() {
			return c
		}
	}
	return stebeassets.EnsureEmbeddedRuntimeScript(filepath.ToSlash(relTarget))
}

// AssembleApplicationScreenGraph combines SwiftSyntax AST analysis and MountedGraphExplorer runtime truth
// into canonical `stebev1.ApplicationScreenGraph` and `stebev1.SampleDataScenarioManifest` artifacts.
func AssembleApplicationScreenGraph(
	absAppDir string,
	sourceTreeHash string,
	buildID string,
	builtAtUnixMs int64,
	ast *AstAnalysisReport,
	runtime *DerivedRuntimeManifest,
) (*stebev1.ApplicationScreenGraph, *stebev1.SampleDataScenarioManifest) {
	astViewByName := map[string]AstViewAnalysis{}
	for _, v := range ast.Views {
		astViewByName[v.TypeName] = v
	}

	appID := "com.stebe." + SlugifyIdentifier(filepath.Base(absAppDir))
	appName := filepath.Base(absAppDir)
	defaultScenarioID := "default"
	renderBackend := "static_ast_only"

	if runtime != nil {
		if runtime.AppIdentifier != "" {
			appID = runtime.AppIdentifier
		}
		if runtime.AppDisplayName != "" {
			appName = runtime.AppDisplayName
		}
		if runtime.DefaultScenarioID != "" {
			defaultScenarioID = runtime.DefaultScenarioID
		}
		renderBackend = "headless_mac_catalyst_coretext"
	}

	lockedAppearance := ast.LockedColorScheme
	if runtime != nil && runtime.LockedAppearance != "" {
		lockedAppearance = runtime.LockedAppearance
	}

	graph := &stebev1.ApplicationScreenGraph{
		SchemaVersion:    3,
		AppIdentifier:    appID,
		AppDisplayName:   appName,
		BuildId:          buildID,
		SourceTreeHash:   sourceTreeHash,
		BuiltAtUnixMs:    builtAtUnixMs,
		RenderBackend:    renderBackend,
		LockedAppearance: lockedAppearance,
		DeviceProfiles: []*stebev1.DeviceHardwareProfile{
			{
				ProfileId:       "iphone-17-pro",
				DisplayName:     "iPhone 17 Pro",
				LogicalWidthPt:  402,
				LogicalHeightPt: 874,
				PixelScale:      3.0,
				CornerRadiusPt:  55,
				SafeAreaInsetsPt: &stebev1.EdgeInsetsPoints{
					Top: 62, Leading: 0, Bottom: 34, Trailing: 0,
				},
				TopCutoutKind: "dynamic_island",
			},
			{
				ProfileId:       "iphone-12-mini",
				DisplayName:     "iPhone 12 mini",
				LogicalWidthPt:  375,
				LogicalHeightPt: 812,
				PixelScale:      3.0,
				CornerRadiusPt:  44,
				SafeAreaInsetsPt: &stebev1.EdgeInsetsPoints{
					Top: 50, Leading: 0, Bottom: 34, Trailing: 0,
				},
				TopCutoutKind: "notch",
			},
		},
		DynamicTypePresets: []*stebev1.DynamicTypePreset{
			{PresetId: "default", DisplayName: "Default (100%)"},
			{PresetId: "accessibility_large", DisplayName: "Large Text (AX1)"},
		},
	}

	scenarioManifest := &stebev1.SampleDataScenarioManifest{
		SchemaVersion:     2,
		DefaultScenarioId: defaultScenarioID,
	}

	mountedSwiftTypes := map[string]string{} // swiftTypeName -> screenSiteId
	siteByID := map[string]*stebev1.ScreenSiteDefinition{}
	unverifiedBySite := map[string][]*stebev1.UnverifiedInteractionSite{}
	unverifiedDedup := map[string]bool{}
	var allUnverified []*stebev1.UnverifiedInteractionSite

	addUnverified := func(u *stebev1.UnverifiedInteractionSite) {
		locKey := ""
		if u.SourceLocation != nil {
			locKey = fmt.Sprintf("%s:%d", u.SourceLocation.RelativeFilePath, u.SourceLocation.StartLine)
		}
		key := strings.Join([]string{u.ScreenSiteId, u.UnverifiedKind, u.ControlLabel, locKey}, "|")
		if unverifiedDedup[key] {
			return
		}
		unverifiedDedup[key] = true
		u.UnverifiedId = fmt.Sprintf("unv-%d", len(allUnverified)+1)
		allUnverified = append(allUnverified, u)
		if u.ScreenSiteId != "" {
			unverifiedBySite[u.ScreenSiteId] = append(unverifiedBySite[u.ScreenSiteId], u)
		}
	}

	if runtime != nil {
		for _, sc := range runtime.Scenarios {
			graph.AvailableScenarioIds = append(graph.AvailableScenarioIds, sc.ScenarioID)
			scenarioManifest.Scenarios = append(scenarioManifest.Scenarios, &stebev1.SampleDataScenarioSummary{
				ScenarioId:         sc.ScenarioID,
				DisplayTitle:       sc.DisplayTitle,
				Description:        sc.DescriptionText,
				PinnedClockIso8601: sc.PinnedClockISO8601,
			})
		}

		for _, reg := range runtime.Regions {
			graph.Regions = append(graph.Regions, &stebev1.ApplicationRegion{
				RegionId:          reg.RegionID,
				DisplayTitle:      reg.DisplayTitle,
				RegionKind:        reg.RegionKind,
				RootScreenSiteIds: reg.RootScreenSiteIDs,
			})
		}

		for _, ru := range runtime.UnverifiedSites {
			addUnverified(&stebev1.UnverifiedInteractionSite{
				ScreenSiteId:   ru.ScreenSiteID,
				StateId:        ru.StateID,
				UnverifiedKind: ru.UnverifiedKind,
				ControlLabel:   ru.ControlLabel,
				Reason:         ru.Reason,
				SourceLocation: &stebev1.SourceCodeLocation{
					RelativeFilePath: ru.RelativeFilePath,
					StartLine:        ru.StartLine,
				},
				FramePt: ru.FramePt.ToProto(),
			})
		}

		for _, rs := range runtime.ScreenSites {
			mountedSwiftTypes[rs.SwiftTypeName] = rs.ScreenSiteID
			var states []*stebev1.StackedScreenState
			for _, st := range rs.StackedStates {
				states = append(states, &stebev1.StackedScreenState{
					StateId:                          st.StateID,
					DisplayTitle:                     st.DisplayTitle,
					StateGroup:                       st.StateGroup,
					IsDefaultState:                   st.IsDefaultState,
					CallerScreenSiteId:               st.CallerScreenSiteID,
					ScenarioId:                       st.ScenarioID,
					ModelStateSummary:                st.ModelStateSummary,
					BehaviouralHash:                  st.BehaviouralHash,
					VisualGroupKey:                   st.VisualGroupKey,
					HasSameVisualDifferentNextAction: st.HasSameVisualDifferentNextAct,
					DistinctNextActionDescriptions:   st.DistinctNextActionDescriptions,
				})
			}

			displayTitle := rs.DisplayTitle
			if (rs.PresentationKind == "modal_sheet" || rs.PresentationKind == "pushed_detail") && rs.SwiftTypeName != "" {
				displayTitle = HumanizeSwiftTypeName(rs.SwiftTypeName)
			}

			site := &stebev1.ScreenSiteDefinition{
				ScreenSiteId:        rs.ScreenSiteID,
				DisplayTitle:        displayTitle,
				RegionId:            rs.RegionID,
				SwiftTypeName:       rs.SwiftTypeName,
				PresentationKind:    rs.PresentationKind,
				CallerScreenSiteIds: rs.CallerScreenSiteIDs,
				StackedStates:       states,
				CoverageStatus:      parseCoverageStatus(rs.CoverageStatus),
			}

			if av, ok := astViewByName[rs.SwiftTypeName]; ok {
				site.SourceLocation = av.Location.ToProto()
				site.UsedComponentNames = av.TransitiveComponents
				site.UsedCopySymbols = av.TransitiveCopySymbols
				site.UsedDesignTokenNames = av.TransitiveDesignTokens
				site.UnresolvedSymbolReferences = av.UnresolvedSymbolReferences
				// Propagate AST unverified constructs from this screen and its inline reusable components
				for _, au := range av.UnverifiedConstructs {
					if au.Kind == "unopened_menu" {
						// Runtime already captured physical frame & label for mounted menus where visible; skip duplicate generic menu if runtime caught one on this screen.
						hasRuntimeMenu := false
						for _, existing := range unverifiedBySite[rs.ScreenSiteID] {
							if existing.UnverifiedKind == "unopened_menu" {
								hasRuntimeMenu = true
								break
							}
						}
						if hasRuntimeMenu {
							continue
						}
					}
					addUnverified(&stebev1.UnverifiedInteractionSite{
						ScreenSiteId:   rs.ScreenSiteID,
						StateId:        "default",
						UnverifiedKind: au.Kind,
						ControlLabel:   au.Label,
						Reason:         au.Reason,
						SourceLocation: au.Location.ToProto(),
					})
				}
				for _, compName := range av.TransitiveComponents {
					if cv, cOk := astViewByName[compName]; cOk {
						for _, cu := range cv.UnverifiedConstructs {
							if cu.Kind == "unopened_menu" {
								hasRuntimeMenu := false
								for _, existing := range unverifiedBySite[rs.ScreenSiteID] {
									if existing.UnverifiedKind == "unopened_menu" {
										hasRuntimeMenu = true
										break
									}
								}
								if hasRuntimeMenu {
									continue
								}
							}
							addUnverified(&stebev1.UnverifiedInteractionSite{
								ScreenSiteId:   rs.ScreenSiteID,
								StateId:        "default",
								UnverifiedKind: cu.Kind,
								ControlLabel:   compName + ": " + cu.Label,
								Reason:         cu.Reason,
								SourceLocation: cu.Location.ToProto(),
							})
						}
					}
				}
			}

			graph.ScreenSites = append(graph.ScreenSites, site)
			siteByID[site.ScreenSiteId] = site
		}

		for _, re := range runtime.TransitionEdges {
			graph.TransitionEdges = append(graph.TransitionEdges, &stebev1.NavigationTransitionEdge{
				EdgeId:                     re.EdgeID,
				ScenarioId:                 re.ScenarioID,
				SourceScreenSiteId:         re.SourceScreenSiteID,
				SourceStateId:              re.SourceStateID,
				TriggerNodeId:              re.TriggerNodeID,
				TriggerFramePt:             re.TriggerFramePt.ToProto(),
				TargetScreenSiteId:         re.TargetScreenSiteID,
				TargetStateId:              re.TargetStateID,
				ActionName:                 re.ActionName,
				HumanLabel:                 re.HumanLabel,
				TransitionKind:             parseTransitionKind(re.TransitionKind),
				ModelDeltaSummary:          re.ModelDeltaSummary,
				RequiresScroll:             re.RequiresScroll,
				IsCycleBackEdge:            re.IsCycleBackEdge,
				FlowIds:                    re.FlowIDs,
				CoverageStatus:             parseCoverageStatus(re.CoverageStatus),
				VerificationSource:         re.VerificationSource,
				FoldedHomogeneousItemCount: re.FoldedHomogeneousItemCount,
			})
		}

		for _, rf := range runtime.NamedFlows {
			flow := &stebev1.NamedUserFlow{
				FlowId:               rf.FlowID,
				DisplayTitle:         rf.DisplayTitle,
				EntryScreenSiteId:    rf.EntryScreenSiteID,
				OrderedScreenSiteIds: rf.OrderedScreenSiteIDs,
				EdgeIds:              rf.EdgeIDs,
				CoverageStatus:       parseCoverageStatus(rf.CoverageStatus),
			}
			graph.NamedFlows = append(graph.NamedFlows, flow)
			for _, sid := range rf.OrderedScreenSiteIDs {
				if s, ok := siteByID[sid]; ok {
					s.ParticipatingFlowIds = appendUniqueString(s.ParticipatingFlowIds, rf.FlowID)
				}
			}
		}
	}

	// Honesty Invariant: Add every AST `screen_or_sheet` view not mounted at runtime as an explicit
	// `static_unreached` screen site (or `static_declared` when runtime was skipped), never silently dropping it.
	var unreachedSiteIDs []string
	for _, av := range ast.Views {
		if av.Classification != "screen_or_sheet" {
			continue
		}
		if _, alreadyMounted := mountedSwiftTypes[av.TypeName]; alreadyMounted {
			continue
		}
		if strings.HasSuffix(av.TypeName, "ScenarioHostView") || strings.Contains(av.TypeName, "SelfTest") {
			continue
		}

		siteID := SlugifyIdentifier(av.TypeName)
		for siteByID[siteID] != nil {
			siteID += "-static"
		}
		mountedSwiftTypes[av.TypeName] = siteID
		unreachedSiteIDs = append(unreachedSiteIDs, siteID)

		presKind := "static_unreached"
		reason := fmt.Sprintf("%s is declared in Swift source (%s:%d) but was not mounted by any scenario exploration path.", av.TypeName, av.Location.RelativeFilePath, av.Location.StartLine)
		if runtime == nil {
			reason = fmt.Sprintf("%s was discovered via SwiftSyntax static analysis only (--skip-render / no mounted scenario target).", av.TypeName)
		}

		site := &stebev1.ScreenSiteDefinition{
			ScreenSiteId:     siteID,
			DisplayTitle:     HumanizeSwiftTypeName(av.TypeName),
			RegionId:         "unreached-static",
			SwiftTypeName:    av.TypeName,
			PresentationKind: presKind,
			SourceLocation:   av.Location.ToProto(),
			StackedStates: []*stebev1.StackedScreenState{
				{
					StateId:        "unmounted",
					DisplayTitle:   "Declared in Source (Unmounted)",
					StateGroup:     "static_only",
					IsDefaultState: true,
					ScenarioId:     defaultScenarioID,
				},
			},
			UsedComponentNames:         av.TransitiveComponents,
			UsedCopySymbols:            av.TransitiveCopySymbols,
			UsedDesignTokenNames:       av.TransitiveDesignTokens,
			CoverageStatus:             stebev1.GraphCoverageStatus_GRAPH_COVERAGE_STATUS_DECLARED_IN_SOURCE_CODE,
			UnresolvedSymbolReferences: av.UnresolvedSymbolReferences,
		}
		graph.ScreenSites = append(graph.ScreenSites, site)
		siteByID[siteID] = site

		addUnverified(&stebev1.UnverifiedInteractionSite{
			ScreenSiteId:   siteID,
			StateId:        "unmounted",
			UnverifiedKind: "unreached_screen",
			ControlLabel:   av.TypeName,
			Reason:         reason,
			SourceLocation: av.Location.ToProto(),
		})
	}

	if len(unreachedSiteIDs) > 0 {
		regTitle := "Declared in Source (Unmounted)"
		if runtime == nil {
			regTitle = "Static SwiftUI Screens"
		}
		graph.Regions = append(graph.Regions, &stebev1.ApplicationRegion{
			RegionId:          "unreached-static",
			DisplayTitle:      regTitle,
			RegionKind:        "unreached_static",
			RootScreenSiteIds: unreachedSiteIDs,
		})
	}

	// Wire static AST presentation edges into any `static_unreached` screens (including presentations
	// triggered inside reusable components or root navigation/tab shells)
	// so `stebe map` and `stebe impact` trace their callers & flows while marking them `static_ast_only` + `UNVERIFIED`.
	screensUsingComponent := map[string][]string{}
	for _, s := range graph.ScreenSites {
		for _, comp := range s.UsedComponentNames {
			screensUsingComponent[comp] = appendUniqueString(screensUsingComponent[comp], s.ScreenSiteId)
		}
	}

	staticEdgeDedup := map[string]bool{}
	for _, e := range graph.TransitionEdges {
		staticEdgeDedup[e.SourceScreenSiteId+"->"+e.TargetScreenSiteId] = true
	}

	for _, av := range ast.Views {
		for _, p := range av.StaticPresentations {
			dstSiteID, ok := mountedSwiftTypes[p.TargetViewTypeName]
			if !ok {
				continue
			}
			dstSite := siteByID[dstSiteID]
			if dstSite == nil {
				continue
			}
			// Only add static fallback edges when no runtime-verified edge already reaches dstSite from that caller.
			var sourceSiteIDs []string
			if srcID, isScreen := mountedSwiftTypes[av.TypeName]; isScreen {
				sourceSiteIDs = []string{srcID}
			} else if av.Classification == "root_container" {
				// Root shell `.sheet` modifiers: trace which screens or components trigger it, or attach to root tabs if global.
				for _, reg := range graph.Regions {
					if reg.RegionKind != "unreached_static" && reg.RegionKind != "modal_surface" {
						for _, rootID := range reg.RootScreenSiteIds {
							sourceSiteIDs = appendUniqueString(sourceSiteIDs, rootID)
						}
					}
				}
			} else {
				sourceSiteIDs = screensUsingComponent[av.TypeName]
			}

			for _, srcID := range sourceSiteIDs {
				if srcID == dstSiteID || staticEdgeDedup[srcID+"->"+dstSiteID] {
					continue
				}
				// Only synthesize static edges when runtime was skipped OR dstSite was unreached at runtime.
				if runtime != nil && dstSite.PresentationKind != "static_unreached" {
					continue
				}
				staticEdgeDedup[srcID+"->"+dstSiteID] = true
				dstSite.CallerScreenSiteIds = appendUniqueString(dstSite.CallerScreenSiteIds, srcID)

				srcSite := siteByID[srcID]
				srcState := "default"
				var inheritedFlows []string
				if srcSite != nil {
					if len(srcSite.StackedStates) > 0 {
						srcState = srcSite.StackedStates[0].StateId
					}
					inheritedFlows = append([]string(nil), srcSite.ParticipatingFlowIds...)
					for _, fid := range inheritedFlows {
						dstSite.ParticipatingFlowIds = appendUniqueString(dstSite.ParticipatingFlowIds, fid)
					}
				}

				kindEnum := stebev1.NavigationTransitionKind_NAVIGATION_TRANSITION_KIND_PUSH
				if p.Kind == "sheet" {
					kindEnum = stebev1.NavigationTransitionKind_NAVIGATION_TRANSITION_KIND_SHEET
				} else if p.Kind == "tab" {
					kindEnum = stebev1.NavigationTransitionKind_NAVIGATION_TRANSITION_KIND_TAB_SWITCH
				}

				label := p.LabelExpr
				if label == "" {
					label = p.Kind + " → " + p.TargetViewTypeName
				}
				graph.TransitionEdges = append(graph.TransitionEdges, &stebev1.NavigationTransitionEdge{
					EdgeId:             fmt.Sprintf("edge-static-%d", len(graph.TransitionEdges)+1),
					SourceScreenSiteId: srcID,
					SourceStateId:      srcState,
					TargetScreenSiteId: dstSiteID,
					TargetStateId:      dstSite.StackedStates[0].StateId,
					ActionName:         "static." + p.Kind + "." + p.TargetViewTypeName,
					HumanLabel:         label + " (static unmounted)",
					TransitionKind:     kindEnum,
					FlowIds:            inheritedFlows,
					CoverageStatus:     stebev1.GraphCoverageStatus_GRAPH_COVERAGE_STATUS_UNVERIFIED,
					VerificationSource: "static_ast_only",
				})
			}
		}
	}

	// Populate exact AST `@ViewBuilder` branch coverage (`executed / total`).
	executedSet := map[string]bool{}
	if runtime != nil {
		for _, bid := range runtime.ExecutedBranchIDs {
			executedSet[bid] = true
		}
	}
	var executedCount uint32
	for _, br := range ast.Branches {
		hit := executedSet[br.BranchID]
		if hit {
			executedCount++
		}
		graph.ViewBranches = append(graph.ViewBranches, &stebev1.ViewBranchCoverageRecord{
			BranchId:          br.BranchID,
			EnclosingViewType: br.EnclosingViewType,
			BranchKind:        br.BranchKind,
			ConditionSummary:  br.ConditionSummary,
			ExecutedAtRuntime: hit,
			SourceLocation:    br.Location.ToProto(),
		})
	}
	graph.TotalViewBranchCount = uint32(len(ast.Branches))
	graph.ExecutedViewBranchCount = executedCount

	// Attach per-screen unverified sites and finalize coverage statuses.
	for _, s := range graph.ScreenSites {
		s.UnverifiedSites = unverifiedBySite[s.ScreenSiteId]
		if s.PresentationKind == "static_unreached" {
			s.CoverageStatus = stebev1.GraphCoverageStatus_GRAPH_COVERAGE_STATUS_DECLARED_IN_SOURCE_CODE
		} else if len(s.UnverifiedSites) > 0 {
			s.CoverageStatus = stebev1.GraphCoverageStatus_GRAPH_COVERAGE_STATUS_UNVERIFIED
		}
	}
	graph.UnverifiedSites = allUnverified

	if runtime == nil {
		graph.OverallCoverageStatus = stebev1.GraphCoverageStatus_GRAPH_COVERAGE_STATUS_DECLARED_IN_SOURCE_CODE
	} else if len(allUnverified) > 0 {
		graph.OverallCoverageStatus = stebev1.GraphCoverageStatus_GRAPH_COVERAGE_STATUS_UNVERIFIED
	} else if runtime.HitExplorationLimit {
		graph.OverallCoverageStatus = stebev1.GraphCoverageStatus_GRAPH_COVERAGE_STATUS_PARTIALLY_CHECKED_WITHIN_LIMIT
	} else {
		graph.OverallCoverageStatus = stebev1.GraphCoverageStatus_GRAPH_COVERAGE_STATUS_EXHAUSTIVELY_CHECKED
	}

	// Build ReusableComponents with exact reverse screen & flow usage.
	for _, av := range ast.Views {
		if av.Classification != "reusable_component" {
			continue
		}
		var usedInScreens []string
		var usedInFlows []string
		for _, s := range graph.ScreenSites {
			if containsString(s.UsedComponentNames, av.TypeName) {
				usedInScreens = appendUniqueString(usedInScreens, s.ScreenSiteId)
				for _, fid := range s.ParticipatingFlowIds {
					usedInFlows = appendUniqueString(usedInFlows, fid)
				}
			}
		}
		var childComps []string
		for _, rt := range av.ReferencedTypeNames {
			if cv, ok := astViewByName[rt]; ok && cv.Classification == "reusable_component" && rt != av.TypeName {
				childComps = appendUniqueString(childComps, rt)
			}
		}
		graph.ReusableComponents = append(graph.ReusableComponents, &stebev1.ReusableComponentUsageRecord{
			ComponentName:              av.TypeName,
			DefinitionLocation:         av.Location.ToProto(),
			IsSharedAcrossScreens:      len(usedInScreens) > 1,
			UsedInScreenSiteIds:        usedInScreens,
			UsedInFlowIds:              usedInFlows,
			ChildComponentNames:        childComps,
			UsedCopySymbols:            av.TransitiveCopySymbols,
			UsedDesignTokenNames:       av.TransitiveDesignTokens,
			UnresolvedSymbolReferences: av.UnresolvedSymbolReferences,
		})
	}

	// Build CopySymbols with reverse component, screen & flow usage.
	for _, cd := range ast.CopyDefinitions {
		var usedComps, usedScreens, usedFlows []string
		for _, comp := range graph.ReusableComponents {
			if containsString(comp.UsedCopySymbols, cd.Symbol) {
				usedComps = appendUniqueString(usedComps, comp.ComponentName)
			}
		}
		for _, s := range graph.ScreenSites {
			if containsString(s.UsedCopySymbols, cd.Symbol) {
				usedScreens = appendUniqueString(usedScreens, s.ScreenSiteId)
				for _, fid := range s.ParticipatingFlowIds {
					usedFlows = appendUniqueString(usedFlows, fid)
				}
			}
		}
		graph.CopySymbols = append(graph.CopySymbols, &stebev1.CopySymbolUsageRecord{
			CopySymbol:           cd.Symbol,
			PreviewText:          cd.PreviewText,
			DefinitionLocation:   cd.Location.ToProto(),
			UsedInComponentNames: usedComps,
			UsedInScreenSiteIds:  usedScreens,
			UsedInFlowIds:        usedFlows,
		})
	}

	// Build DesignTokens with reverse component, screen & flow usage.
	for _, dt := range ast.DesignTokens {
		var usedComps, usedScreens, usedFlows []string
		for _, comp := range graph.ReusableComponents {
			if containsString(comp.UsedDesignTokenNames, dt.TokenName) {
				usedComps = appendUniqueString(usedComps, comp.ComponentName)
			}
		}
		for _, s := range graph.ScreenSites {
			if containsString(s.UsedDesignTokenNames, dt.TokenName) {
				usedScreens = appendUniqueString(usedScreens, s.ScreenSiteId)
				for _, fid := range s.ParticipatingFlowIds {
					usedFlows = appendUniqueString(usedFlows, fid)
				}
			}
		}
		graph.DesignTokens = append(graph.DesignTokens, &stebev1.DesignTokenDeclaration{
			TokenAxis:            dt.Axis,
			TokenName:            dt.TokenName,
			SourceLocation:       dt.Location.ToProto(),
			UsedInComponentNames: usedComps,
			UsedInScreenSiteIds:  usedScreens,
			UsedInFlowIds:        usedFlows,
		})
	}

	return graph, scenarioManifest
}

// SymbolBlastRadiusReport lists every screen site, user flow, dependent component, and explicit
// `unknown` / `unverified` boundary affected by editing a symbol (`stebe impact`).
type SymbolBlastRadiusReport struct {
	TargetSymbol        string
	MatchedKind         string // "reusable_component", "screen_type", "screen_site", "copy_symbol", "design_token", "domain_or_store_symbol", "unknown"
	VerificationStatus  string // "verified", "partially_verified_with_unverified_boundaries", "unknown_symbol"
	DefinitionLocation  *stebev1.SourceCodeLocation
	AffectedComponents  []string
	AffectedScreenSites []*stebev1.ScreenSiteDefinition
	AffectedFlows       []*stebev1.NamedUserFlow
	AffectedEdges       []*stebev1.NavigationTransitionEdge
	UnverifiedNotes     []string
}

// ComputeSymbolBlastRadius calculates the reverse blast-radius impact of changing a Swift screen,
// reusable component, copy symbol, design token, or domain/store symbol, reporting `unknown` and
// `unverified` boundaries explicitly rather than guessing or silently reporting zero impact.
func ComputeSymbolBlastRadius(
	graph *stebev1.ApplicationScreenGraph,
	ast *AstAnalysisReport,
	symbol string,
) *SymbolBlastRadiusReport {
	trimmed := strings.TrimSpace(symbol)
	report := &SymbolBlastRadiusReport{
		TargetSymbol:       trimmed,
		MatchedKind:        "unknown",
		VerificationStatus: "unknown_symbol",
	}
	if trimmed == "" || graph == nil {
		report.UnverifiedNotes = append(report.UnverifiedNotes, "Empty symbol or missing compiled application graph.")
		return report
	}

	// Build reverse component dependency map: childComponent -> parentComponents
	reverseCompDeps := map[string][]string{}
	compByName := map[string]*stebev1.ReusableComponentUsageRecord{}
	for _, comp := range graph.ReusableComponents {
		compByName[comp.ComponentName] = comp
		for _, child := range comp.ChildComponentNames {
			reverseCompDeps[child] = appendUniqueString(reverseCompDeps[child], comp.ComponentName)
		}
	}

	expandUpstreamComponents := func(seeds []string) []string {
		visited := map[string]bool{}
		queue := append([]string(nil), seeds...)
		var out []string
		for len(queue) > 0 {
			cur := queue[0]
			queue = queue[1:]
			if cur == "" || visited[cur] {
				continue
			}
			visited[cur] = true
			out = append(out, cur)
			for _, p := range reverseCompDeps[cur] {
				if !visited[p] {
					queue = append(queue, p)
				}
			}
		}
		return out
	}

	affectedSiteIDs := map[string]bool{}
	affectedCompSet := map[string]bool{}
	var notes []string
	addNote := func(n string) {
		notes = appendUniqueString(notes, n)
	}

	// 1. Match ScreenSite (by Swift struct name or screen_site_id)
	for _, site := range graph.ScreenSites {
		if strings.EqualFold(site.SwiftTypeName, trimmed) {
			report.MatchedKind = "screen_type"
			report.DefinitionLocation = site.SourceLocation
			affectedSiteIDs[site.ScreenSiteId] = true
		} else if strings.EqualFold(site.ScreenSiteId, trimmed) {
			report.MatchedKind = "screen_site"
			report.DefinitionLocation = site.SourceLocation
			affectedSiteIDs[site.ScreenSiteId] = true
		}
	}

	// 2. Match ReusableComponent
	if report.MatchedKind == "unknown" {
		for _, comp := range graph.ReusableComponents {
			if strings.EqualFold(comp.ComponentName, trimmed) {
				report.MatchedKind = "reusable_component"
				report.DefinitionLocation = comp.DefinitionLocation
				for _, up := range expandUpstreamComponents([]string{comp.ComponentName}) {
					affectedCompSet[up] = true
					if rec, ok := compByName[up]; ok {
						for _, sid := range rec.UsedInScreenSiteIds {
							affectedSiteIDs[sid] = true
						}
					}
				}
				break
			}
		}
	}

	// 3. Match CopySymbol
	if report.MatchedKind == "unknown" {
		for _, cs := range graph.CopySymbols {
			leaf := lastDotSegment(cs.CopySymbol)
			if strings.EqualFold(cs.CopySymbol, trimmed) || (strings.Contains(trimmed, ".") && strings.HasSuffix(strings.ToLower(cs.CopySymbol), strings.ToLower(trimmed))) || (len(trimmed) >= 6 && strings.EqualFold(leaf, trimmed)) {
				report.MatchedKind = "copy_symbol"
				report.DefinitionLocation = cs.DefinitionLocation
				for _, up := range expandUpstreamComponents(cs.UsedInComponentNames) {
					affectedCompSet[up] = true
					if rec, ok := compByName[up]; ok {
						for _, sid := range rec.UsedInScreenSiteIds {
							affectedSiteIDs[sid] = true
						}
					}
				}
				for _, sid := range cs.UsedInScreenSiteIds {
					affectedSiteIDs[sid] = true
				}
				break
			}
		}
	}

	// 4. Match DesignToken
	if report.MatchedKind == "unknown" {
		for _, dt := range graph.DesignTokens {
			leaf := lastDotSegment(dt.TokenName)
			if strings.EqualFold(dt.TokenName, trimmed) || strings.EqualFold(leaf, trimmed) {
				report.MatchedKind = "design_token"
				report.DefinitionLocation = dt.SourceLocation
				for _, up := range expandUpstreamComponents(dt.UsedInComponentNames) {
					affectedCompSet[up] = true
					if rec, ok := compByName[up]; ok {
						for _, sid := range rec.UsedInScreenSiteIds {
							affectedSiteIDs[sid] = true
						}
					}
				}
				for _, sid := range dt.UsedInScreenSiteIds {
					affectedSiteIDs[sid] = true
				}
				break
			}
		}
	}

	// 5. Match non-View Swift general symbols (domain models, stores, reducers, helpers) from AST
	if report.MatchedKind == "unknown" && ast != nil {
		var matchedSym *AstGeneralSymbol
		for i := range ast.GeneralSymbols {
			if strings.EqualFold(ast.GeneralSymbols[i].SymbolName, trimmed) {
				matchedSym = &ast.GeneralSymbols[i]
				break
			}
		}
		// Also check root_container views
		var matchedRootView *AstViewAnalysis
		if matchedSym == nil {
			for i := range ast.Views {
				if strings.EqualFold(ast.Views[i].TypeName, trimmed) {
					matchedRootView = &ast.Views[i]
					break
				}
			}
		}

		if matchedRootView != nil {
			report.MatchedKind = "root_container_view"
			report.DefinitionLocation = matchedRootView.Location.ToProto()
			for _, site := range graph.ScreenSites {
				affectedSiteIDs[site.ScreenSiteId] = true
			}
			addNote(fmt.Sprintf("%s is the root container shell; edits potentially affect every screen hosted inside it.", matchedRootView.TypeName))
		} else if matchedSym != nil {
			report.MatchedKind = "domain_or_store_symbol (" + matchedSym.SymbolKind + ")"
			report.DefinitionLocation = matchedSym.Location.ToProto()

			// Reverse symbol reference BFS across GeneralSymbols -> AstViews -> ScreenSites
			revGeneral := map[string][]string{}
			for _, gs := range ast.GeneralSymbols {
				for _, ref := range gs.ReferencedIdentifiers {
					revGeneral[ref] = appendUniqueString(revGeneral[ref], gs.SymbolName)
				}
			}
			reachableSymbols := map[string]bool{matchedSym.SymbolName: true}
			q := []string{matchedSym.SymbolName}
			for len(q) > 0 && len(reachableSymbols) < 120 {
				cur := q[0]
				q = q[1:]
				for _, caller := range revGeneral[cur] {
					if !reachableSymbols[caller] {
						reachableSymbols[caller] = true
						q = append(q, caller)
					}
				}
			}

			siteBySwiftType := map[string]string{}
			for _, s := range graph.ScreenSites {
				siteBySwiftType[s.SwiftTypeName] = s.ScreenSiteId
			}

			var directComps []string
			for _, v := range ast.Views {
				hits := false
				for _, u := range v.ReferencedTypeNames {
					if reachableSymbols[u] {
						hits = true
						break
					}
				}
				if !hits {
					for _, u := range v.ReferencedIdentifiers {
						if reachableSymbols[u] {
							hits = true
							break
						}
					}
				}
				if !hits {
					for _, u := range v.UnresolvedSymbolReferences {
						if reachableSymbols[u] {
							hits = true
							break
						}
					}
				}
				if !hits {
					continue
				}
				if sid, isScreen := siteBySwiftType[v.TypeName]; isScreen {
					affectedSiteIDs[sid] = true
				} else if v.Classification == "reusable_component" {
					directComps = appendUniqueString(directComps, v.TypeName)
				} else if v.Classification == "root_container" {
					for _, s := range graph.ScreenSites {
						affectedSiteIDs[s.ScreenSiteId] = true
					}
				}
			}
			for _, up := range expandUpstreamComponents(directComps) {
				affectedCompSet[up] = true
				if rec, ok := compByName[up]; ok {
					for _, sid := range rec.UsedInScreenSiteIds {
						affectedSiteIDs[sid] = true
					}
				}
			}
			addNote(fmt.Sprintf("UNVERIFIED RUNTIME DATAFLOW: %s is a Swift %s (%s:%d), not a View; affected screens were traced statically via identifier reference closure and may include indirect store/protocol consumers SwiftSyntax cannot prove without full type-checking.",
				matchedSym.SymbolName, matchedSym.SymbolKind, matchedSym.Location.RelativeFilePath, matchedSym.Location.StartLine))
		}
	}

	if report.MatchedKind == "unknown" {
		report.VerificationStatus = "unknown_symbol"
		report.UnverifiedNotes = []string{
			fmt.Sprintf("UNKNOWN SYMBOL: %q was not found among compiled screens, reusable Views, copy symbols, design tokens, or Swift type/function declarations.", trimmed),
		}
		return report
	}

	for c := range affectedCompSet {
		report.AffectedComponents = append(report.AffectedComponents, c)
	}
	sort.Strings(report.AffectedComponents)

	affectedFlowIDs := map[string]bool{}
	for _, site := range graph.ScreenSites {
		if !affectedSiteIDs[site.ScreenSiteId] {
			continue
		}
		report.AffectedScreenSites = append(report.AffectedScreenSites, site)
		for _, fid := range site.ParticipatingFlowIds {
			affectedFlowIDs[fid] = true
		}
		if site.PresentationKind == "static_unreached" {
			loc := ""
			if site.SourceLocation != nil {
				loc = fmt.Sprintf(" (%s:%d)", site.SourceLocation.RelativeFilePath, site.SourceLocation.StartLine)
			}
			addNote(fmt.Sprintf("UNVERIFIED UNMOUNTED SCREEN: %s%s is declared in Swift source but was never mounted at runtime; its runtime transitions and states are unverified.", site.SwiftTypeName, loc))
		}
		for _, u := range site.UnverifiedSites {
			if u.UnverifiedKind == "unreached_screen" {
				continue
			}
			loc := ""
			if u.SourceLocation != nil && u.SourceLocation.RelativeFilePath != "" {
				loc = fmt.Sprintf(" [%s:%d]", u.SourceLocation.RelativeFilePath, u.SourceLocation.StartLine)
			}
			addNote(fmt.Sprintf("UNVERIFIED INTERACTION on %s (%s): %s — %s%s", site.ScreenSiteId, u.UnverifiedKind, u.ControlLabel, u.Reason, loc))
		}
	}

	// Check if any screen in the graph uses `AnyView` / dynamic view erasure that could hide dynamic usages of a View component.
	if report.MatchedKind == "reusable_component" || report.MatchedKind == "screen_type" {
		for _, u := range graph.UnverifiedSites {
			if u.UnverifiedKind == "unresolved_dynamic_view" {
				loc := ""
				if u.SourceLocation != nil && u.SourceLocation.RelativeFilePath != "" {
					loc = fmt.Sprintf(" (%s:%d)", u.SourceLocation.RelativeFilePath, u.SourceLocation.StartLine)
				}
				addNote(fmt.Sprintf("TYPE-ERASED BOUNDARY on %s%s: %s may hide dynamic runtime child Views from static component closure.", u.ScreenSiteId, loc, u.ControlLabel))
			}
		}
	}

	if len(report.AffectedScreenSites) == 0 {
		addNote(fmt.Sprintf("UNMOUNTED / UNREACHED SYMBOL: %q matched as %s, but zero mounted screens currently reference it.", trimmed, report.MatchedKind))
	}

	for _, e := range graph.TransitionEdges {
		if affectedSiteIDs[e.SourceScreenSiteId] || affectedSiteIDs[e.TargetScreenSiteId] {
			report.AffectedEdges = append(report.AffectedEdges, e)
			for _, fid := range e.FlowIds {
				affectedFlowIDs[fid] = true
			}
			if e.VerificationSource == "static_ast_only" {
				addNote(fmt.Sprintf("UNVERIFIED STATIC EDGE: %s -> %s (%s) was inferred from SwiftSyntax AST and not physically traversed at runtime.", e.SourceScreenSiteId, e.TargetScreenSiteId, e.HumanLabel))
			}
		}
	}

	for _, f := range graph.NamedFlows {
		if affectedFlowIDs[f.FlowId] {
			report.AffectedFlows = append(report.AffectedFlows, f)
		}
	}

	report.UnverifiedNotes = notes
	if len(report.UnverifiedNotes) > 0 || graph.OverallCoverageStatus != stebev1.GraphCoverageStatus_GRAPH_COVERAGE_STATUS_EXHAUSTIVELY_CHECKED {
		report.VerificationStatus = "partially_verified_with_unverified_boundaries"
	} else {
		report.VerificationStatus = "verified"
	}
	return report
}

// Helpers

func parseCoverageStatus(raw string) stebev1.GraphCoverageStatus {
	switch raw {
	case "GRAPH_COVERAGE_STATUS_EXHAUSTIVELY_CHECKED":
		return stebev1.GraphCoverageStatus_GRAPH_COVERAGE_STATUS_EXHAUSTIVELY_CHECKED
	case "GRAPH_COVERAGE_STATUS_PARTIALLY_CHECKED_WITHIN_LIMIT":
		return stebev1.GraphCoverageStatus_GRAPH_COVERAGE_STATUS_PARTIALLY_CHECKED_WITHIN_LIMIT
	case "GRAPH_COVERAGE_STATUS_UNVERIFIED":
		return stebev1.GraphCoverageStatus_GRAPH_COVERAGE_STATUS_UNVERIFIED
	default:
		return stebev1.GraphCoverageStatus_GRAPH_COVERAGE_STATUS_DECLARED_IN_SOURCE_CODE
	}
}

func parseTransitionKind(raw string) stebev1.NavigationTransitionKind {
	switch raw {
	case "NAVIGATION_TRANSITION_KIND_PUSH":
		return stebev1.NavigationTransitionKind_NAVIGATION_TRANSITION_KIND_PUSH
	case "NAVIGATION_TRANSITION_KIND_REPLACE":
		return stebev1.NavigationTransitionKind_NAVIGATION_TRANSITION_KIND_REPLACE
	case "NAVIGATION_TRANSITION_KIND_SHEET":
		return stebev1.NavigationTransitionKind_NAVIGATION_TRANSITION_KIND_SHEET
	case "NAVIGATION_TRANSITION_KIND_POPOVER":
		return stebev1.NavigationTransitionKind_NAVIGATION_TRANSITION_KIND_POPOVER
	case "NAVIGATION_TRANSITION_KIND_DISMISS":
		return stebev1.NavigationTransitionKind_NAVIGATION_TRANSITION_KIND_DISMISS
	case "NAVIGATION_TRANSITION_KIND_TAB_SWITCH":
		return stebev1.NavigationTransitionKind_NAVIGATION_TRANSITION_KIND_TAB_SWITCH
	case "NAVIGATION_TRANSITION_KIND_WITHIN_SCREEN_STATE_CHANGE":
		return stebev1.NavigationTransitionKind_NAVIGATION_TRANSITION_KIND_WITHIN_SCREEN_STATE_CHANGE
	default:
		return stebev1.NavigationTransitionKind_NAVIGATION_TRANSITION_KIND_UNSPECIFIED
	}
}

func SlugifyIdentifier(input string) string {
	var out []rune
	prevUpper := false
	for i, r := range input {
		if unicode.IsUpper(r) {
			if i > 0 && !prevUpper && len(out) > 0 && out[len(out)-1] != '-' {
				out = append(out, '-')
			}
			out = append(out, unicode.ToLower(r))
			prevUpper = true
		} else if unicode.IsLetter(r) || unicode.IsDigit(r) {
			out = append(out, r)
			prevUpper = false
		} else {
			if len(out) > 0 && out[len(out)-1] != '-' {
				out = append(out, '-')
			}
			prevUpper = false
		}
	}
	for len(out) > 0 && out[len(out)-1] == '-' {
		out = out[:len(out)-1]
	}
	if len(out) == 0 {
		return "screen"
	}
	return string(out)
}

func HumanizeSwiftTypeName(typeName string) string {
	cleaned := typeName
	if strings.HasPrefix(cleaned, "Phone") && len(cleaned) > 5 {
		cleaned = cleaned[5:]
	}
	if strings.HasSuffix(cleaned, "Screen") && len(cleaned) > 6 {
		cleaned = cleaned[:len(cleaned)-6]
	}
	var b strings.Builder
	for i, r := range cleaned {
		if i > 0 && unicode.IsUpper(r) {
			b.WriteByte(' ')
		}
		b.WriteRune(r)
	}
	if b.Len() == 0 {
		return typeName
	}
	return b.String()
}

func lastDotSegment(s string) string {
	if idx := strings.LastIndexByte(s, '.'); idx >= 0 && idx+1 < len(s) {
		return s[idx+1:]
	}
	return s
}

func containsString(list []string, target string) bool {
	for _, s := range list {
		if s == target {
			return true
		}
	}
	return false
}

func appendUniqueString(list []string, item string) []string {
	if item == "" || containsString(list, item) {
		return list
	}
	return append(list, item)
}
