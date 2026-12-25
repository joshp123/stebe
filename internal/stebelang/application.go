package stebelang

import (
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strings"
	"sync"

	stebe "github.com/joshp123/stebe"
)

// PreparedApplication holds staged Swift sources produced by `stebe-lang build`
// ready for parallel simulator compilation, contract test execution, and storyboard capture.
type PreparedApplication struct {
	Name      string
	AppSource string
	BundleDir string
}

// PrepareApplicationSwift runs `stebe-lang build` and stages all generated + pure-Foundation Swift sources.
func PrepareApplicationSwift(source, output, workspace string) (*PreparedApplication, error) {
	if err := ValidateHandWrittenSwift(source); err != nil {
		return nil, err
	}
	if err := Run("build", source, output); err != nil {
		return nil, err
	}
	raw, err := os.ReadFile(filepath.Join(output, "product-name"))
	if err != nil {
		return nil, fmt.Errorf("expected one Stebe app declaration: %w", err)
	}
	name := string(raw)
	if name == "" || filepath.Base(name) != name || !filepath.IsLocal(name) {
		return nil, fmt.Errorf("invalid app name %q", name)
	}
	swift := filepath.Join(output, "swift")
	if err := copySource(output, swift, "Application.swift"); err != nil {
		return nil, err
	}
	if err := stageHandWrittenSwift(source, swift); err != nil {
		return nil, err
	}
	appSource := filepath.Join(workspace, name)
	if err := os.CopyFS(appSource, os.DirFS(swift)); err != nil {
		return nil, err
	}
	return &PreparedApplication{
		Name:      name,
		AppSource: appSource,
		BundleDir: filepath.Join(output, name+".app"),
	}, nil
}

// BuildProductAndRunTests compiles the iOS Simulator `.app` bundle and runs `<source>/Tests/`
// contract tests concurrently against the staged Swift sources.
func BuildProductAndRunTests(source string, prep *PreparedApplication) error {
	var wg sync.WaitGroup
	var appErr, testErr error
	wg.Add(2)
	go func() {
		defer wg.Done()
		appErr = buildSimulatorProduct(prep.Name, prep.AppSource, prep.BundleDir)
	}()
	go func() {
		defer wg.Done()
		testErr = runContractTests(source, prep.Name, prep.AppSource)
	}()
	wg.Wait()
	if appErr != nil {
		return appErr
	}
	return testErr
}

// CompileApplication returns the exact Swift source directory for both the
// simulator product and the existing Apple renderer.
func CompileApplication(source, output, workspace string) (string, error) {
	prep, err := PrepareApplicationSwift(source, output, workspace)
	if err != nil {
		return "", err
	}
	if err := BuildProductAndRunTests(source, prep); err != nil {
		return "", err
	}
	return prep.AppSource, nil
}

func stageHandWrittenSwift(source, swift string) error {
	if err := ValidateHandWrittenSwift(source); err != nil {
		return err
	}
	srcEntries, err := os.ReadDir(source)
	if err != nil {
		return err
	}
	for _, e := range srcEntries {
		n := e.Name()
		if e.IsDir() || filepath.Ext(n) != ".swift" {
			continue
		}
		if _, err := os.Stat(filepath.Join(swift, n)); err == nil {
			return fmt.Errorf("hand-written Swift file %q collides with generated compiler output", n)
		}
		if err := copySource(source, swift, n); err != nil {
			return err
		}
	}
	return nil
}

func hashSwiftInputs(tag string, files []string) (string, error) {
	sorted := append([]string(nil), files...)
	sort.Strings(sorted)
	h := sha256.New()
	h.Write([]byte(tag))
	for _, p := range sorted {
		b, err := os.ReadFile(p)
		if err != nil {
			return "", err
		}
		h.Write([]byte(filepath.Base(p)))
		h.Write([]byte{0})
		h.Write(b)
		h.Write([]byte{0})
	}
	return hex.EncodeToString(h.Sum(nil))[:20], nil
}

func buildSimulatorProduct(name, source, bundle string) error {
	files, err := filepath.Glob(filepath.Join(source, "*.swift"))
	if err != nil {
		return err
	}
	cacheKey, err := hashSwiftInputs("stebe-simapp-v1:"+name+":", files)
	if err != nil {
		return err
	}
	cacheRoot := filepath.Join(os.TempDir(), "stebe-simapp-cache-v1")
	cachedBundle := filepath.Join(cacheRoot, cacheKey, name+".app")
	if info, statErr := os.Stat(filepath.Join(cachedBundle, name)); statErr == nil && !info.IsDir() {
		if err := os.MkdirAll(bundle, 0o755); err != nil {
			return err
		}
		return os.CopyFS(bundle, os.DirFS(cachedBundle))
	}

	if err := os.MkdirAll(bundle, 0755); err != nil {
		return err
	}
	plist := fmt.Sprintf(`<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>%[1]s</string>
<key>CFBundleIdentifier</key><string>dev.stebe.sample.%[2]s</string>
<key>CFBundleName</key><string>%[1]s</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>MinimumOSVersion</key><string>27.0</string>
<key>UIDeviceFamily</key><array><integer>1</integer></array>
<key>UILaunchScreen</key><dict/>
<key>UIApplicationSceneManifest</key><dict>
<key>UIApplicationSupportsMultipleScenes</key><false/>
</dict>
</dict></plist>
`, name, strings.ReplaceAll(name, "_", "-"))
	if err := os.WriteFile(filepath.Join(bundle, "Info.plist"), []byte(plist), 0644); err != nil {
		return err
	}
	args := []string{"--sdk", "iphonesimulator", "swiftc", "-target", "arm64-apple-ios27.0-simulator", "-swift-version", "6", "-parse-as-library", "-Onone", "-module-name", name, "-o", filepath.Join(bundle, name)}
	c := exec.Command("xcrun", append(args, files...)...)
	c.Stdout = os.Stdout
	c.Stderr = os.Stderr
	if err := c.Run(); err != nil {
		return fmt.Errorf("compile simulator app: %w", err)
	}
	if b, err := exec.Command("codesign", "-s", "-", bundle).CombinedOutput(); err != nil {
		return fmt.Errorf("sign simulator app: %w: %s", err, b)
	}
	// Populate cache best-effort atomically so subsequent builds copy in ~5ms.
	if err := os.MkdirAll(cacheRoot, 0o755); err == nil {
		if tmpDir, tErr := os.MkdirTemp(cacheRoot, "stage-*"); tErr == nil {
			dst := filepath.Join(tmpDir, name+".app")
			if cpErr := os.CopyFS(dst, os.DirFS(bundle)); cpErr == nil {
				_ = os.Rename(tmpDir, filepath.Join(cacheRoot, cacheKey))
			}
			_ = os.RemoveAll(tmpDir)
		}
	}
	return nil
}

func resolveCompiledRedlinerBinary(scriptPath string) (string, error) {
	raw, err := os.ReadFile(scriptPath)
	if err != nil {
		return "", err
	}
	sum := sha256.Sum256(append([]byte("stebe-redline-v1:"), raw...))
	key := hex.EncodeToString(sum[:])[:20]
	cacheDir := filepath.Join(os.TempDir(), "stebe-redline-cache-v1")
	binPath := filepath.Join(cacheDir, "optical_redline-"+key)
	if info, statErr := os.Stat(binPath); statErr == nil && !info.IsDir() {
		return binPath, nil
	}
	if err := os.MkdirAll(cacheDir, 0o755); err != nil {
		return "", err
	}
	tmpBin := filepath.Join(cacheDir, fmt.Sprintf("tmp-%s-%d", key, os.Getpid()))
	cmd := exec.Command("xcrun", "swiftc", "-O", scriptPath, "-o", tmpBin)
	if out, err := cmd.CombinedOutput(); err != nil {
		_ = os.Remove(tmpBin)
		return "", fmt.Errorf("compile optical_redline.swift: %w\n%s", err, strings.TrimSpace(string(out)))
	}
	if err := os.Rename(tmpBin, binPath); err != nil {
		_ = os.Remove(tmpBin)
		if info, statErr := os.Stat(binPath); statErr == nil && !info.IsDir() {
			return binPath, nil
		}
		return "", err
	}
	return binPath, nil
}

func InspectLayout(renders, output string) error {
	script := stebe.EnsureEmbeddedRuntimeScript("lang/optical_redline.swift")
	binPath, err := resolveCompiledRedlinerBinary(script)
	if err != nil {
		return err
	}
	c := exec.Command(binPath, renders, filepath.Join(output, "layout.png"), "4")
	var buf strings.Builder
	c.Stdout = io.MultiWriter(os.Stdout, &buf)
	c.Stderr = os.Stderr
	if err := c.Run(); err != nil {
		return fmt.Errorf("inspect rendered layouts: %w", err)
	}
	cleanReport := strings.ReplaceAll(buf.String(), filepath.Join(output, "layout.png"), "layout.png")
	if err := os.WriteFile(filepath.Join(output, "layout.txt"), []byte(cleanReport), 0o644); err != nil {
		return fmt.Errorf("write layout.txt: %w", err)
	}
	return nil
}
