package stebelang

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

func writeStubStebeCompiler(t *testing.T, dir string) string {
	t.Helper()
	stub := filepath.Join(dir, "fake-stebe-lang.sh")
	script := `#!/usr/bin/env bash
set -euo pipefail
verb="$1"
if [[ "$verb" == "dependencies" ]]; then
    echo '{"Schemas":[],"Samples":[]}'
    exit 0
fi
if [[ "$verb" == "build" ]]; then
    out="$3"
    mkdir -p "$out/swift"
    printf 'CounterDemo' > "$out/product-name"
    cat > "$out/Application.swift" <<'EOF'
import SwiftUI
@main
struct CounterDemoApplication: App {
    var body: some Scene { WindowGroup { CounterScreen() } }
}
EOF
    cat > "$out/StebeStoryboardHost.swift" <<'EOF'
import SwiftUI
#if STEBE_EXPORT_HOST
@main
struct CounterStoryboardHost {
    static func main() {}
}
#endif
EOF
    cat > "$out/swift/CounterScreen.swift" <<'EOF'
import SwiftUI
struct CounterScreen: View {
    var body: some View {
        NavigationStack {
            Text("Counter")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Add") {}
                    }
                }
        }
    }
}
EOF
    exit 0
fi
exit 1
`
	if err := os.WriteFile(stub, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	return stub
}

func TestCompileApplicationRunsContractTestsAndFailsOnRegression(t *testing.T) {
	if _, err := exec.LookPath("xcrun"); err != nil {
		t.Skip("requires xcrun / Xcode toolchain")
	}

	root := t.TempDir()
	stub := writeStubStebeCompiler(t, root)
	t.Setenv("STEBE_LANG", stub)

	appDir := filepath.Join(root, "CounterApp")
	testsDir := filepath.Join(appDir, "Tests")
	if err := os.MkdirAll(testsDir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(appDir, "Counter.stebe"), []byte("module Counter\n"), 0o644); err != nil {
		t.Fatal(err)
	}

	// Pure Foundation + Observation domain store (no SwiftUI).
	workingStore := `import Foundation
import Observation

@Observable
@MainActor
public final class CounterStore {
    public var count: Int = 0
    public init() {}
    public func increment() { count += 1 }
}
`
	storePath := filepath.Join(appDir, "CounterStore.swift")
	if err := os.WriteFile(storePath, []byte(workingStore), 0o644); err != nil {
		t.Fatal(err)
	}

	// 1. @main contract test (Exercise*.swift) exercising @MainActor store + iOS compile target.
	atMainTest := `import Foundation

@main
struct ExerciseCounter {
    @MainActor
    static func main() {
        #if !os(iOS)
        fatalError("expected os(iOS) contract test target")
        #endif
        let store = CounterStore()
        precondition(store.count == 0, "expected initial count 0")
        store.increment()
        precondition(store.count == 1, "expected count 1 after increment, got \(store.count)")
        print("PASS: ExerciseCounter")
    }
}
`
	if err := os.WriteFile(filepath.Join(testsDir, "ExerciseCounter.swift"), []byte(atMainTest), 0o644); err != nil {
		t.Fatal(err)
	}

	// 2. Top-level executable contract test (*ContractTests.swift without @main).
	topLevelTest := `import Foundation

MainActor.assumeIsolated {
    let store = CounterStore()
    store.increment()
    store.increment()
    precondition(store.count == 2, "expected count 2 after two increments, got \(store.count)")
}
print("PASS: StoreContractTests")
`
	if err := os.WriteFile(filepath.Join(testsDir, "StoreContractTests.swift"), []byte(topLevelTest), 0o644); err != nil {
		t.Fatal(err)
	}

	// 3. Non-standalone XCTest suite in Tests/ should be skipped rather than failing standalone execution.
	xcTest := `import XCTest
final class IgnoredContractTests: XCTestCase {}
`
	if err := os.WriteFile(filepath.Join(testsDir, "IgnoredContractTests.swift"), []byte(xcTest), 0o644); err != nil {
		t.Fatal(err)
	}

	// Snapshot temp dirs before running to ensure no leaked stebe-contract-test-* directories remain.
	beforeTmp, _ := filepath.Glob(filepath.Join(os.TempDir(), "stebe-contract-test-*"))

	// Passing store -> CompileApplication succeeds and runs both contract tests cleanly.
	if _, err := CompileApplication(appDir, filepath.Join(root, "out-pass"), t.TempDir()); err != nil {
		t.Fatalf("CompileApplication with passing contract tests failed: %v", err)
	}

	afterTmp, _ := filepath.Glob(filepath.Join(os.TempDir(), "stebe-contract-test-*"))
	if len(afterTmp) > len(beforeTmp) {
		t.Fatalf("leaked temporary contract test binaries: before=%v after=%v", beforeTmp, afterTmp)
	}

	// Silent no-op regression in store -> CompileApplication MUST fail with contract failure output!
	brokenStore := strings.Replace(workingStore, "count += 1", "/* silent no-op bug */", 1)
	if err := os.WriteFile(storePath, []byte(brokenStore), 0o644); err != nil {
		t.Fatal(err)
	}
	_, err := CompileApplication(appDir, filepath.Join(root, "out-fail"), t.TempDir())
	if err == nil {
		t.Fatalf("expected CompileApplication to fail when CounterStore.increment() is a silent no-op")
	}
	if !strings.Contains(err.Error(), "ExerciseCounter.swift") || !strings.Contains(err.Error(), "expected count 1 after increment") {
		t.Fatalf("expected failure error to include test name and precondition output, got:\n%v", err)
	}

	afterFailTmp, _ := filepath.Glob(filepath.Join(os.TempDir(), "stebe-contract-test-*"))
	if len(afterFailTmp) > len(beforeTmp) {
		t.Fatalf("leaked temporary contract test binaries after failure: before=%v after=%v", beforeTmp, afterFailTmp)
	}
}
