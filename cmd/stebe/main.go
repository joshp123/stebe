// Command stebe compiles untouched SwiftUI applications + typed scenarios into decoupled Protobuf
// bundles, CoreText HTML fragments, Chrome PNG contact sheets, and dense plain-text maps & impact
// reports, and serves the live-syncing read-only spatial viewer.
package main

import (
	"errors"
	"flag"
	"fmt"
	"github.com/joshp123/stebe/internal/stebelang"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strings"

	"github.com/joshp123/stebe/gen/go/stebev1"
	"github.com/joshp123/stebe/internal/analyzer"
	"github.com/joshp123/stebe/internal/builder"
	"github.com/joshp123/stebe/internal/server"
	"google.golang.org/protobuf/proto"
)

func main() {
	os.Exit(runStebeCLI(os.Args[1:]))
}

func runStebeCLI(args []string) int {
	if len(args) == 0 {
		printStebeUsage()
		return 2
	}

	subcommand := args[0]
	rest := args[1:]

	if len(rest) > 0 && stebelang.IsProject(rest[0]) {
		switch subcommand {
		case "map", "impact", "compare", "sig":
			if (subcommand == "compare" || subcommand == "impact") && len(rest) != 2 {
				printStebeUsage()
				return 2
			}
			if err := stebelang.Run(subcommand, rest...); err != nil {
				var exit *exec.ExitError
				if errors.As(err, &exit) {
					return exit.ExitCode()
				}
				fmt.Fprintln(os.Stderr, err)
				return 1
			}
			return 0
		}
	}
	switch subcommand {
	case "fmt":
		return runFmtCommand(rest)
	case "check":
		return runCheckCommand(rest)
	case "build":
		return runBuildCommand(rest)
	case "xcode-phase":
		return runXcodePhaseCommand(rest)
	case "map":
		return runMapCommand(rest)
	case "impact":
		return runImpactCommand(rest)
	case "serve":
		return runServeCommand(rest)
	case "sig":
		if len(rest) == 0 {
			fmt.Fprintln(os.Stderr, "stebe sig: missing <stebeSourceDir>")
		} else {
			fmt.Fprintf(os.Stderr, "stebe sig: %q is not a .stebe project\n", rest[0])
		}
		printStebeUsage()
		return 2
	case "-h", "--help", "help":
		printStebeUsage()
		return 0
	default:
		fmt.Fprintf(os.Stderr, "stebe: unknown subcommand %q\n\n", subcommand)
		printStebeUsage()
		return 2
	}
}

func printStebeUsage() {
	fmt.Fprintln(os.Stderr, `Usage:
  stebe build <stebeSourceDir> [--out <outDir>] [--no-render|--skip-render] [--allow-unverified]
  stebe check <stebeSourceDir>
  stebe fmt <stebeSourceDir> [--check]
  stebe sig <stebeSourceDir>
  stebe compare <originalDir> <candidateDir>
  stebe map <appDirOrXcodeproj> [--out <outDir>]
  stebe impact <appDirOrXcodeproj> <symbol> [--out <outDir>]
  stebe serve <appDirOrXcodeproj> [--out <outDir>] [--listen 0.0.0.0:7890] [--canvas-dir <dir>] [--skip-render]
  stebe build <appDirOrXcodeproj> [--out <outDir>] [--no-render|--skip-render] [--exporter <script>]
  stebe xcode-phase [<appDirOrXcodeproj>] [--out <outDir>]`)
}

func runCheckCommand(args []string) int {
	pos, flagArgs := splitPositionalAndFlagArgs(args, map[string]bool{})
	fs := flag.NewFlagSet("check", flag.ContinueOnError)
	if err := fs.Parse(flagArgs); err != nil {
		return 2
	}
	if len(pos) != 1 {
		fmt.Fprintln(os.Stderr, "stebe check: usage: stebe check <stebeSourceDir>")
		return 2
	}
	if !stebelang.IsProject(pos[0]) {
		fmt.Fprintf(os.Stderr, "stebe check: %q is not a .stebe project\n", pos[0])
		return 2
	}
	if err := stebelang.Check(pos[0]); err != nil {
		var exit *exec.ExitError
		if errors.As(err, &exit) {
			return exit.ExitCode()
		}
		fmt.Fprintln(os.Stderr, err)
		return 1
	}
	return 0
}

func runFmtCommand(args []string) int {
	pos, flagArgs := splitPositionalAndFlagArgs(args, map[string]bool{})
	fs := flag.NewFlagSet("fmt", flag.ContinueOnError)
	checkOnly := fs.Bool("check", false, "Exit 1 listing unformatted files without writing")
	if err := fs.Parse(flagArgs); err != nil {
		return 2
	}
	if len(pos) != 1 {
		fmt.Fprintln(os.Stderr, "stebe fmt: usage: stebe fmt <stebeSourceDir> [--check]")
		return 2
	}
	target := pos[0]
	if filepath.Ext(target) != ".stebe" && !stebelang.IsProject(target) {
		fmt.Fprintf(os.Stderr, "stebe fmt: %q is not a .stebe project or file\n", target)
		return 2
	}
	if err := stebelang.Format(target, *checkOnly); err != nil {
		var exit *exec.ExitError
		if errors.As(err, &exit) {
			return exit.ExitCode()
		}
		fmt.Fprintln(os.Stderr, err)
		return 1
	}
	return 0
}

func splitPositionalAndFlagArgs(args []string, valueFlags map[string]bool) (positionals []string, flagArgs []string) {
	for i := 0; i < len(args); i++ {
		arg := args[i]
		if strings.HasPrefix(arg, "-") {
			flagArgs = append(flagArgs, arg)
			if !strings.Contains(arg, "=") && valueFlags[arg] && i+1 < len(args) {
				i++
				flagArgs = append(flagArgs, args[i])
			}
		} else {
			positionals = append(positionals, arg)
		}
	}
	return positionals, flagArgs
}

func runBuildCommand(args []string) int {
	pos, flagArgs := splitPositionalAndFlagArgs(args, map[string]bool{
		"--out": true, "-out": true,
		"--exporter": true, "-exporter": true,
	})
	fs := flag.NewFlagSet("build", flag.ContinueOnError)
	outDir := fs.String("out", "", "Output directory for Protobuf bundle, native renders, and optical redline contact sheet")
	skipRender := fs.Bool("skip-render", false, "Skip native storyboard rendering and optical redline (runs static, FlowIR, Swift compile, and store/journey checks)")
	noRender := fs.Bool("no-render", false, "Alias for --skip-render")
	allowUnverified := fs.Bool("allow-unverified", false, "Allow .stebe build with no Tests/ contract tests or compiled journeys")
	exporter := fs.String("exporter", "", "Optional explicit path to StebeLayerExporter storyboard script")
	if err := fs.Parse(flagArgs); err != nil {
		return 2
	}
	if len(pos) < 1 {
		fmt.Fprintln(os.Stderr, "stebe build: missing <appDirOrXcodeproj>")
		return 2
	}

	res, err := builder.BuildApplicationArtifacts(builder.BuildApplicationOptions{
		AppDirectory:       pos[0],
		OutputDirectory:    *outDir,
		SkipRender:         *skipRender || *noRender,
		AllowUnverified:    *allowUnverified,
		ExporterScriptPath: *exporter,
	})
	if err != nil {
		fmt.Fprintf(os.Stderr, "stebe build failed: %v\n", err)
		return 1
	}

	fmt.Printf("Stebe build complete (%s)\n", res.BuildID)
	fmt.Printf("  App:           %s (%s)\n", res.Graph.AppDisplayName, res.Graph.AppIdentifier)
	fmt.Printf("  Output:        %s\n", res.OutputDirectory)
	fmt.Printf("  Graph:         %d regions, %d screens, %d edges, %d flows, %d/%d AST branches hit, %d reusable components, %d unverified boundaries\n",
		len(res.Graph.Regions), len(res.Graph.ScreenSites), len(res.Graph.TransitionEdges),
		len(res.Graph.NamedFlows), res.Graph.ExecutedViewBranchCount, res.Graph.TotalViewBranchCount,
		len(res.Graph.ReusableComponents), len(res.Graph.UnverifiedSites))
	if res.RenderSkipped {
		fmt.Printf("  Renders:       SKIPPED (--no-render / --skip-render; static graph + Swift/store checks only)\n")
	} else {
		renderKind := "HTML/Protobuf"
		if res.Graph.RenderBackend == "stebe_lang_native_catalyst" {
			renderKind = "native PNG/Protobuf"
		}
		fmt.Printf("  Renders:       %d %s screen variants exported\n", len(res.Graph.RenderedFragments), renderKind)
		if res.VisualParity != nil {
			fmt.Printf("  Visual Parity: %d Chrome PNG proofs (avg content diff %.2f%%, max %.2f%%)\n",
				res.VisualParity.ScreenCount, res.VisualParity.AverageContentDiffPct, res.VisualParity.MaxContentDiffPct)
		}
		if res.ContactSheetPath != "" {
			fmt.Printf("  Contact Sheet: %s\n", res.ContactSheetPath)
		}
	}
	if res.SignatureIndexPath != "" {
		fmt.Printf("  Signatures:    %s\n", res.SignatureIndexPath)
	}
	return 0
}

func runXcodePhaseCommand(args []string) int {
	pos, flagArgs := splitPositionalAndFlagArgs(args, map[string]bool{"--out": true, "-out": true})
	fs := flag.NewFlagSet("xcode-phase", flag.ContinueOnError)
	outDir := fs.String("out", "", "Optional output directory")
	if err := fs.Parse(flagArgs); err != nil {
		return 2
	}
	target := ""
	if len(pos) > 0 {
		target = pos[0]
	} else if envProj := os.Getenv("PROJECT_FILE_PATH"); envProj != "" {
		target = envProj
	} else if envSrc := os.Getenv("SRCROOT"); envSrc != "" {
		target = envSrc
	}
	if target == "" {
		fmt.Fprintln(os.Stderr, "stebe xcode-phase: provide <appDirOrXcodeproj> or run inside Xcode ($PROJECT_FILE_PATH)")
		return 2
	}

	absTarget, err := filepath.Abs(target)
	if err != nil {
		fmt.Fprintf(os.Stderr, "stebe xcode-phase: %v\n", err)
		return 1
	}
	absOut, err := builder.ResolveDefaultOutputDirectory(absTarget, *outDir)
	if err != nil {
		fmt.Fprintf(os.Stderr, "stebe xcode-phase: %v\n", err)
		return 1
	}

	if curHash, hErr := analyzer.ComputeSourceTreeHash(absTarget); hErr == nil && curHash != "" {
		if rawPb, rErr := os.ReadFile(filepath.Join(absOut, "application_screen_graph.pb")); rErr == nil {
			var g stebev1.ApplicationScreenGraph
			if proto.Unmarshal(rawPb, &g) == nil && g.SourceTreeHash == curHash && len(g.RenderedFragments) > 0 {
				fmt.Printf("stebe xcode-phase: bundle already in sync (%s, hash %s)\n", g.BuildId, curHash)
				return 0
			}
		}
	}

	return runBuildCommand(append([]string{absTarget}, flagArgs...))
}

func runMapCommand(args []string) int {
	pos, flagArgs := splitPositionalAndFlagArgs(args, map[string]bool{"--out": true, "-out": true})
	fs := flag.NewFlagSet("map", flag.ContinueOnError)
	outDir := fs.String("out", "", "Optional build output directory")
	if err := fs.Parse(flagArgs); err != nil {
		return 2
	}
	if len(pos) < 1 {
		fmt.Fprintln(os.Stderr, "stebe map: missing <appDirOrXcodeproj>")
		return 2
	}
	graph, _, err := builder.LoadOrCompileGraphAndAst(pos[0], *outDir)
	if err != nil {
		fmt.Fprintf(os.Stderr, "stebe map failed: %v\n", err)
		return 1
	}
	fmt.Print(builder.FormatApplicationGraphMap(graph))
	return 0
}

func runImpactCommand(args []string) int {
	pos, flagArgs := splitPositionalAndFlagArgs(args, map[string]bool{"--out": true, "-out": true})
	fs := flag.NewFlagSet("impact", flag.ContinueOnError)
	outDir := fs.String("out", "", "Optional build output directory")
	if err := fs.Parse(flagArgs); err != nil {
		return 2
	}
	if len(pos) < 2 {
		fmt.Fprintln(os.Stderr, "stebe impact: usage: stebe impact <appDirOrXcodeproj> <symbol> [--out <outDir>]")
		return 2
	}
	graph, astReport, err := builder.LoadOrCompileGraphAndAst(pos[0], *outDir)
	if err != nil {
		fmt.Fprintf(os.Stderr, "stebe impact failed: %v\n", err)
		return 1
	}
	impact := analyzer.ComputeSymbolBlastRadius(graph, astReport, pos[1])
	fmt.Print(builder.FormatImpactReport(impact))
	if impact.VerificationStatus == "unknown_symbol" {
		return 2
	}
	return 0
}

func runServeCommand(args []string) int {
	pos, flagArgs := splitPositionalAndFlagArgs(args, map[string]bool{
		"--out": true, "-out": true,
		"--listen": true, "-listen": true,
		"--canvas-dir": true, "-canvas-dir": true,
		"--exporter": true, "-exporter": true,
	})
	fs := flag.NewFlagSet("serve", flag.ContinueOnError)
	outDir := fs.String("out", "", "Output directory for compiled artifacts")
	listenAddr := fs.String("listen", "0.0.0.0:7890", "HTTP listen address")
	canvasDir := fs.String("canvas-dir", "", "Directory containing decoupled canvas/ web assets")
	skipRender := fs.Bool("skip-render", false, "Serve static AST graph without Catalyst rendering")
	exporter := fs.String("exporter", "", "Optional explicit path to StebeLayerExporter run_exporter.sh")
	if err := fs.Parse(flagArgs); err != nil {
		return 2
	}
	if len(pos) < 1 {
		fmt.Fprintln(os.Stderr, "stebe serve: missing <appDirOrXcodeproj>")
		return 2
	}

	srv, err := server.NewSpatialCanvasHTTPServer(server.SpatialCanvasServerConfig{
		AppDirectory:       pos[0],
		OutputDirectory:    *outDir,
		CanvasDirectory:    *canvasDir,
		SkipRender:         *skipRender,
		ExporterScriptPath: *exporter,
	})
	if err != nil {
		fmt.Fprintf(os.Stderr, "stebe serve failed: %v\n", err)
		return 1
	}
	defer srv.Close()

	fmt.Printf("Stebe Spatial Viewer listening on http://%s (live Swift source sync enabled)\n", *listenAddr)
	if err := http.ListenAndServe(*listenAddr, srv.Handler()); err != nil {
		fmt.Fprintf(os.Stderr, "stebe serve error: %v\n", err)
		return 1
	}
	return 0
}
