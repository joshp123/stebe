package stebelang

import (
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"sort"
	"strings"
	"time"
)

type contractTestFile struct {
	path      string
	hasAtMain bool
}

// runContractTests compiles and executes any Swift contract exercises in `<source>/Tests/`
// (`Exercise*.swift` or `*ContractTests.swift` with `@main` or top-level executable checks)
// against the compiled Swift modules and staged domain stores (excluding `Application.swift`
// and `StebeStoryboardHost.swift`). Any compile or runtime failure fails `stebe build`.
func runContractTests(source, moduleName, appSource string) error {
	tests, err := discoverContractTests(source)
	if err != nil {
		return err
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
		cleaned := stripSwiftCommentsAndStrings(string(raw))
		hasMain := atMainPattern.MatchString(cleaned)
		if !hasMain && swiftTestImportPattern.MatchString(cleaned) {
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
		if base == "Application.swift" || base == "StebeStoryboardHost.swift" {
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
	cacheKey, err := hashSwiftInputs("stebe-contract-v1:"+moduleName+":"+targetTriple+":", allInputs)
	if err != nil {
		return err
	}
	cacheDir := filepath.Join(os.TempDir(), "stebe-contract-cache-v1")
	cachedBin := filepath.Join(cacheDir, "test-"+cacheKey)

	binPath := cachedBin
	if info, statErr := os.Stat(cachedBin); statErr != nil || info.IsDir() {
		tmpDir, err := os.MkdirTemp("", "stebe-contract-test-*")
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
