package stebelang

import (
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"

	stebe "github.com/joshp123/stebe"
)

func tool(variable, fallback string) string {
	if path := os.Getenv(variable); path != "" {
		return path
	}
	return fallback
}

func IsProject(path string) bool {
	entries, _ := os.ReadDir(path)
	for _, entry := range entries {
		if !entry.IsDir() && filepath.Ext(entry.Name()) == ".stebe" {
			return true
		}
	}
	return false
}

func copySource(source, dest, name string) error {
	if !filepath.IsLocal(name) {
		return fmt.Errorf("invalid source path %q", name)
	}
	b, err := os.ReadFile(filepath.Join(source, name))
	if err != nil {
		return err
	}
	target := filepath.Join(dest, name)
	if err := os.MkdirAll(filepath.Dir(target), 0755); err != nil {
		return err
	}
	return os.WriteFile(target, b, 0644)
}

// Resolve the Blood compiler from the same embedded sources as the native exporter.
func compilerPath() (string, error) {
	if path := os.Getenv("STEBE_LANG"); path != "" {
		return filepath.Abs(path)
	}
	manifest := stebe.EnsureEmbeddedRuntimeScript("lang/package.blood")
	if manifest == "" {
		return "", fmt.Errorf("cannot locate embedded Stebe compiler")
	}
	dir := filepath.Dir(manifest)
	path := filepath.Join(dir, "stebe-lang")
	if _, err := os.Stat(path); err == nil {
		return path, nil
	}
	tmp, err := os.MkdirTemp(dir, "compile-")
	if err != nil {
		return "", err
	}
	defer os.RemoveAll(tmp)
	exe := filepath.Join(tmp, "stebe-lang")
	c := exec.Command(tool("BLOOD", "blood"), "--db", filepath.Join(tmp, "db"), "build", "--dev", "-o", exe)
	c.Dir = dir
	if log, err := c.CombinedOutput(); err != nil {
		return "", fmt.Errorf("build language compiler (requires Blood): %w\n%s", err, log)
	}
	return path, os.Rename(exe, path)
}

func prepare(compiler, source, work, output string) error {
	entries, err := os.ReadDir(source)
	if err != nil {
		return err
	}
	for _, e := range entries {
		if filepath.Ext(e.Name()) == ".stebe" {
			if err := copySource(source, work, e.Name()); err != nil {
				return err
			}
		}
	}
	b, err := exec.Command(compiler, "dependencies", work).Output()
	if err != nil {
		if e, ok := err.(*exec.ExitError); ok {
			return fmt.Errorf("%s", e.Stderr)
		}
		return err
	}
	var deps dependencies
	if err := json.Unmarshal(b, &deps); err != nil {
		return fmt.Errorf("read compiler dependencies: %w", err)
	}
	if err := os.MkdirAll(filepath.Join(output, "swift"), 0755); err != nil {
		return err
	}
	return resolveContracts(source, work, output, deps)
}

// Run uses the same resolved application data for checks, source queries and builds.
func Run(verb string, args ...string) error {
	runArgs := append([]string(nil), args...)
	inputs := 1
	if verb == "compare" {
		inputs = 2
	}
	if len(runArgs) < inputs || (verb == "build" && len(runArgs) < 2) {
		return fmt.Errorf("stebe-lang %s: missing required arguments", verb)
	}
	if verb == "check" || verb == "build" {
		source, err := filepath.Abs(runArgs[0])
		if err != nil {
			return err
		}
		if err := ValidateHandWrittenSwift(source); err != nil {
			return err
		}
	}
	compiler, err := compilerPath()
	if err != nil {
		return err
	}
	tmp, err := os.MkdirTemp("", "stebe-inputs-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(tmp)
	for i := 0; i < inputs; i++ {
		source, err := filepath.Abs(runArgs[i])
		if err != nil {
			return err
		}
		work := filepath.Join(tmp, fmt.Sprint(i))
		output := work
		if verb == "build" {
			output = runArgs[1]
		}
		if err := prepare(compiler, source, work, output); err != nil {
			return err
		}
		runArgs[i] = work
	}
	cmd := exec.Command(compiler, append([]string{verb}, runArgs...)...)
	cmd.Stdout = os.Stdout
	cmd.Stderr = os.Stderr
	return cmd.Run()
}

// Format canonically formats every .stebe file in target (directory or single file),
// or verifies formatting without writing when checkOnly is true.
func Format(target string, checkOnly bool) error {
	absTarget, err := filepath.Abs(target)
	if err != nil {
		return err
	}
	compiler, err := compilerPath()
	if err != nil {
		return err
	}
	args := []string{"fmt", absTarget}
	if checkOnly {
		args = append(args, "--check")
	}
	cmd := exec.Command(compiler, args...)
	cmd.Stdout = os.Stdout
	cmd.Stderr = os.Stderr
	return cmd.Run()
}
