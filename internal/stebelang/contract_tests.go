package stebelang

import (
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"sort"
	"strconv"
	"strings"
	"time"
)

type contractTestFile struct {
	path        string
	hasAtMain   bool
	extraDefines []string
}

// runContractTests compiles and executes compiled `.stebe` journey runners
// (`StebeJourneyRunner.swift`) and Swift store contract exercises in `<source>/Tests/`
// (`Exercise*.swift` or `*ContractTests.swift` with `@main` or top-level executable checks)
// against the compiled Swift modules and staged domain stores.
//
// An app with neither `Tests/` exercises nor a compiled `StebeJourneyRunner.swift` fails
// with E_MISSING_VERIFICATION unless `allowUnverified` is explicitly set.
func runContractTests(source, moduleName, appSource, journeyRunnerPath string, allowUnverified bool) error {
	tests, err := discoverContractTests(source)
	if err != nil {
		return err
	}

	resolvedJourney := journeyRunnerPath
	if resolvedJourney == "" {
		candidate := filepath.Join(appSource, "StebeJourneyRunner.swift")
		if info, statErr := os.Stat(candidate); statErr == nil && !info.IsDir() {
			resolvedJourney = candidate
		}
	}
	hasHandWrittenTests := len(tests) > 0
	compiledJourneyCount := 0
	if resolvedJourney != "" {
		raw, rErr := os.ReadFile(resolvedJourney)
		if rErr != nil {
			return fmt.Errorf("read compiled journey runner %s: %w", filepath.Base(resolvedJourney), rErr)
		}
		content := string(raw)
		compiledJourneyCount = parseCompiledJourneyCount(content)
		journeyTest := contractTestFile{
			path:         resolvedJourney,
			hasAtMain:    swiftHasAtMain(content),
			extraDefines: []string{"STEBE_JOURNEY_TEST", "STEBE_JOURNEY_RUNNER"},
		}
		// Run compiled .stebe journeys + FlowIR bisimulation first, then hand-written store contract tests.
		tests = append([]contractTestFile{journeyTest}, tests...)
	}

	if !hasHandWrittenTests && compiledJourneyCount == 0 {
		if !allowUnverified {
			return fmt.Errorf("error[E_MISSING_VERIFICATION]: app %s has no store contract tests in Tests/ and 0 compiled journeys in .stebe\n  fix: add a `journey` in your .stebe app or a store contract test in Tests/Exercise<Store>.swift (or pass --allow-unverified to bypass)", moduleName)
		}
		fmt.Fprintf(os.Stderr, "warning[E_MISSING_VERIFICATION]: app %s has no store contract tests in Tests/ and 0 compiled journeys (bypassed via --allow-unverified)\n", moduleName)
	}
	if len(tests) == 0 {
		return nil
	}

	appFiles, err := collectContractAppSwiftFiles(appSource)
	if err != nil {
		return err
	}

	sdkPath, targetTriple, err := resolveMacCatalystTestTarget()
	if err != nil {
		return err
	}

	for _, test := range tests {
		if err := runSingleContractTest(moduleName, appFiles, test, sdkPath, targetTriple); err != nil {
			return err
		}
	}
	return nil
}

func discoverContractTests(source string) ([]contractTestFile, error) {
	testsDir := filepath.Join(source, "Tests")
	entries, err := os.ReadDir(testsDir)
	if err != nil {
		if os.IsNotExist(err) {
			return nil, nil
		}
		return nil, fmt.Errorf("read Tests directory: %w", err)
	}

	var matched []contractTestFile
	for _, entry := range entries {
		if entry.IsDir() {
			continue
		}
		name := entry.Name()
		isExercise := strings.HasPrefix(name, "Exercise") && strings.HasSuffix(name, ".swift")
		isContract := strings.HasSuffix(name, "ContractTests.swift")
		if !isExercise && !isContract {
			continue
		}
		fullPath := filepath.Join(testsDir, name)
		raw, err := os.ReadFile(fullPath)
		if err != nil {
			return nil, fmt.Errorf("read contract test %s: %w", name, err)
		}
		content := string(raw)
		hasMain := swiftHasAtMain(content)
		if !hasMain && swiftImportsTestingFramework(content) {
			// XCTest / Swift Testing suites require a test host rather than standalone execution.
			continue
		}
		matched = append(matched, contractTestFile{
			path:      fullPath,
			hasAtMain: hasMain,
		})
	}
	return matched, nil
}

func collectContractAppSwiftFiles(appSource string) ([]string, error) {
	all, err := filepath.Glob(filepath.Join(appSource, "*.swift"))
	if err != nil {
		return nil, err
	}
	sort.Strings(all)
	files := make([]string, 0, len(all))
	for _, p := range all {
		base := filepath.Base(p)
		if base == "Application.swift" || base == "StebeStoryboardHost.swift" || base == "StebeJourneyRunner.swift" {
			continue
		}
		files = append(files, p)
	}
	return files, nil
}

func resolveMacCatalystTestTarget() (sdkPath string, targetTriple string, err error) {
	sdkOut, err := exec.Command("xcrun", "--sdk", "macosx", "--show-sdk-path").CombinedOutput()
	if err != nil {
		return "", "", fmt.Errorf("resolve macOS SDK path for contract tests: %w\n%s", err, strings.TrimSpace(string(sdkOut)))
	}
	sdkPath = strings.TrimSpace(string(sdkOut))

	deployVersion := "27.0"
	if verOut, vErr := exec.Command("xcrun", "--sdk", "macosx", "--show-sdk-version").Output(); vErr == nil {
		ver := strings.TrimSpace(string(verOut))
		if major, _, ok := strings.Cut(ver, "."); ok && major != "" {
			deployVersion = major + ".0"
		} else if ver != "" {
			deployVersion = ver + ".0"
		}
	}

	arch := "arm64"
	if runtime.GOARCH == "amd64" {
		arch = "x86_64"
	}
	return sdkPath, fmt.Sprintf("%s-apple-ios%s-macabi", arch, deployVersion), nil
}

func runSingleContractTest(moduleName string, appFiles []string, test contractTestFile, sdkPath, targetTriple string) error {
	allInputs := append(append([]string(nil), appFiles...), test.path)
	definesTag := strings.Join(test.extraDefines, ",")
	cacheKey, err := hashSwiftInputs("stebe-contract-v2:"+moduleName+":"+targetTriple+":"+definesTag+":", allInputs)
	if err != nil {
		return err
	}
	cacheDir := filepath.Join(os.TempDir(), "stebe-contract-cache-v2")
	cachedBin := filepath.Join(cacheDir, "test-"+cacheKey)

	binPath := cachedBin
	if info, statErr := os.Stat(cachedBin); statErr != nil || info.IsDir() {
		tmpDir, err := os.MkdirTemp("", fmt.Sprintf("stebe-contract-test-%d-*", os.Getpid()))
		if err != nil {
			return fmt.Errorf("create temp dir for contract test %s: %w", filepath.Base(test.path), err)
		}
		defer os.RemoveAll(tmpDir)

		testInputPath := test.path
		if !test.hasAtMain {
			// Multi-file swiftc only permits top-level executable statements in a file named main.swift.
			raw, err := os.ReadFile(test.path)
			if err != nil {
				return fmt.Errorf("read contract test %s: %w", filepath.Base(test.path), err)
			}
			testInputPath = filepath.Join(tmpDir, "main.swift")
			if err := os.WriteFile(testInputPath, raw, 0o600); err != nil {
				return fmt.Errorf("stage top-level contract test %s: %w", filepath.Base(test.path), err)
			}
		}

		builtBin := filepath.Join(tmpDir, "contract-test")
		args := []string{
			"--sdk", "macosx",
			"swiftc",
			"-sdk", sdkPath,
			"-target", targetTriple,
			"-F", filepath.Join(sdkPath, "System", "iOSSupport", "System", "Library", "Frameworks"),
			"-I", filepath.Join(sdkPath, "System", "iOSSupport", "usr", "include"),
			"-L", filepath.Join(sdkPath, "System", "iOSSupport", "usr", "lib"),
			"-swift-version", "6",
			"-Onone",
			"-module-name", moduleName,
		}
		for _, def := range test.extraDefines {
			args = append(args, "-D", def)
		}
		if test.hasAtMain {
			args = append(args, "-parse-as-library")
		}
		args = append(args, "-o", builtBin)
		args = append(args, appFiles...)
		args = append(args, testInputPath)

		compileCmd := exec.Command("xcrun", args...)
		if out, err := compileCmd.CombinedOutput(); err != nil {
			return fmt.Errorf("compile contract test %s: %w\n%s", filepath.Base(test.path), err, strings.TrimSpace(string(out)))
		}
		if mkErr := os.MkdirAll(cacheDir, 0o755); mkErr == nil {
			tmpDst := filepath.Join(cacheDir, fmt.Sprintf("tmp-%s-%d", cacheKey, os.Getpid()))
			if rawBin, rErr := os.ReadFile(builtBin); rErr == nil {
				if wErr := os.WriteFile(tmpDst, rawBin, 0o755); wErr == nil {
					if rnErr := os.Rename(tmpDst, cachedBin); rnErr != nil {
						_ = os.Remove(tmpDst)
					}
				}
			}
		}
		if info, statErr := os.Stat(cachedBin); statErr == nil && !info.IsDir() {
			binPath = cachedBin
		} else {
			binPath = builtBin
		}
	}

	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
	defer cancel()
	runCmd := exec.CommandContext(ctx, binPath)
	out, err := runCmd.CombinedOutput()
	if err != nil {
		return fmt.Errorf("contract test %s failed: %w\n%s", filepath.Base(test.path), err, strings.TrimSpace(string(out)))
	}
	if trimmed := strings.TrimSpace(string(out)); trimmed != "" {
		fmt.Fprintln(os.Stdout, trimmed)
	}
	return nil
}

// parseCompiledJourneyCount extracts the compiler-emitted `// STEBE_JOURNEY_COUNT: N` header.
// If the header is absent (e.g. a standalone runner fixture), returns 1.
func parseCompiledJourneyCount(content string) int {
	const prefix = "// STEBE_JOURNEY_COUNT:"
	for _, line := range strings.Split(content, "\n") {
		trimmed := strings.TrimSpace(line)
		if strings.HasPrefix(trimmed, prefix) {
			val := strings.TrimSpace(strings.TrimPrefix(trimmed, prefix))
			if n, err := strconv.Atoi(val); err == nil && n >= 0 {
				return n
			}
			return 0
		}
	}
	return 1
}
