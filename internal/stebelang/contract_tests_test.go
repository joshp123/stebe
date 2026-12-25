package stebelang

import (
	"fmt"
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

	// Snapshot temp dirs for this test process before running to ensure no leaked directories remain.
	tmpGlob := filepath.Join(os.TempDir(), fmt.Sprintf("stebe-contract-test-%d-*", os.Getpid()))
	beforeTmp, _ := filepath.Glob(tmpGlob)

	// Passing store -> CompileApplication succeeds and runs both contract tests cleanly.
	if _, err := CompileApplication(appDir, filepath.Join(root, "out-pass"), t.TempDir()); err != nil {
		t.Fatalf("CompileApplication with passing contract tests failed: %v", err)
	}

	afterTmp, _ := filepath.Glob(tmpGlob)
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

	afterFailTmp, _ := filepath.Glob(tmpGlob)
	if len(afterFailTmp) > len(beforeTmp) {
		t.Fatalf("leaked temporary contract test binaries after failure: before=%v after=%v", beforeTmp, afterFailTmp)
	}
}

func TestMissingVerificationFailsWithoutTestsOrJourneyRunner(t *testing.T) {
	if _, err := exec.LookPath("xcrun"); err != nil {
		t.Skip("requires xcrun / Xcode toolchain")
	}

	root := t.TempDir()
	stub := writeStubStebeCompiler(t, root)
	t.Setenv("STEBE_LANG", stub)

	appDir := filepath.Join(root, "UnverifiedApp")
	if err := os.MkdirAll(appDir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(appDir, "Counter.stebe"), []byte("module Counter\n"), 0o644); err != nil {
		t.Fatal(err)
	}

	_, err := CompileApplication(appDir, filepath.Join(root, "out"), t.TempDir())
	if err == nil || !strings.Contains(err.Error(), "E_MISSING_VERIFICATION") {
		t.Fatalf("expected E_MISSING_VERIFICATION when neither Tests/ nor StebeJourneyRunner.swift exist, got: %v", err)
	}
}

func TestCompiledStebeJourneyRunnerExecutesAutomatically(t *testing.T) {
	if _, err := exec.LookPath("xcrun"); err != nil {
		t.Skip("requires xcrun / Xcode toolchain")
	}

	root := t.TempDir()
	journeyPass := filepath.Join(root, "journey-pass-compiler.sh")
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
    printf 'JourneyDemo' > "$out/product-name"
    cat > "$out/Application.swift" <<'EOF'
import SwiftUI
@main
struct JourneyDemoApplication: App {
    var body: some Scene { WindowGroup { Text("JourneyDemo") } }
}
EOF
    cat > "$out/swift/JourneyScreen.swift" <<'EOF'
import SwiftUI
struct JourneyScreen: View {
    var body: some View { Text("Hello") }
}
EOF
    cat > "$out/StebeJourneyRunner.swift" <<'EOF'
import Foundation
#if STEBE_JOURNEY_RUNNER
@main
struct StebeJourneyRunnerMain {
    @MainActor
    static func main() {
        let store = JourneyStore()
        store.step()
        precondition(store.steps == 1, "expected journey step to execute")
        print("PASS: StebeJourneyRunner")
    }
}
#endif
EOF
    exit 0
fi
exit 1
`
	if err := os.WriteFile(journeyPass, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("STEBE_LANG", journeyPass)

	appDir := filepath.Join(root, "JourneyApp")
	if err := os.MkdirAll(appDir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(appDir, "Journey.stebe"), []byte("module Journey\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	storeSrc := `import Foundation
import Observation

@Observable
@MainActor
public final class JourneyStore {
    public var steps: Int = 0
    public init() {}
    public func step() { steps += 1 }
}
`
	storePath := filepath.Join(appDir, "JourneyStore.swift")
	if err := os.WriteFile(storePath, []byte(storeSrc), 0o644); err != nil {
		t.Fatal(err)
	}

	// No Tests/ directory at all — compiled StebeJourneyRunner.swift satisfies verification and passes!
	if _, err := CompileApplication(appDir, filepath.Join(root, "out-ok"), t.TempDir()); err != nil {
		t.Fatalf("expected compiled StebeJourneyRunner.swift to pass without Tests/, got: %v", err)
	}

	// Breaking the store causes StebeJourneyRunner.swift to fail the build!
	broken := strings.Replace(storeSrc, "steps += 1", "/* broken */", 1)
	if err := os.WriteFile(storePath, []byte(broken), 0o644); err != nil {
		t.Fatal(err)
	}
	if _, err := CompileApplication(appDir, filepath.Join(root, "out-fail"), t.TempDir()); err == nil || !strings.Contains(err.Error(), "StebeJourneyRunner.swift") {
		t.Fatalf("expected broken store to fail StebeJourneyRunner.swift, got: %v", err)
	}
}

func TestCheckRunsSwiftTypecheckOnEmittedSwiftAndDomainStores(t *testing.T) {
	if _, err := exec.LookPath("xcrun"); err != nil {
		t.Skip("requires xcrun / Xcode toolchain")
	}

	root := t.TempDir()
	stub := filepath.Join(root, "typecheck-compiler.sh")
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
    printf 'TypecheckDemo' > "$out/product-name"
    cat > "$out/Application.swift" <<'EOF'
import SwiftUI
@main
struct TypecheckDemoApp: App {
    var body: some Scene { WindowGroup { DemoView(store: DemoStore()) } }
}
EOF
    cat > "$out/swift/DemoView.swift" <<'EOF'
import SwiftUI
struct DemoView: View {
    let store: DemoStore
    var body: some View {
        Text(store.greeting())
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
	t.Setenv("STEBE_LANG", stub)

	appDir := filepath.Join(root, "DemoApp")
	if err := os.MkdirAll(appDir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(appDir, "Demo.stebe"), []byte("module Demo\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	validStore := `import Foundation
import Observation

@Observable
public final class DemoStore {
    public init() {}
    public func greeting() -> String { "Hello" }
}
`
	storePath := filepath.Join(appDir, "DemoStore.swift")
	if err := os.WriteFile(storePath, []byte(validStore), 0o644); err != nil {
		t.Fatal(err)
	}

	if err := Check(appDir); err != nil {
		t.Fatalf("Check(valid) failed unexpectedly: %v", err)
	}

	// Break store method signature -> `stebe check` MUST fail via swiftc -typecheck!
	brokenStore := strings.Replace(validStore, `greeting() -> String { "Hello" }`, `greeting() -> Int { 42 }`, 1)
	if err := os.WriteFile(storePath, []byte(brokenStore), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := Check(appDir); err == nil || !strings.Contains(err.Error(), "swiftc -typecheck failed") {
		t.Fatalf("expected Check() to fail with swiftc -typecheck on mismatched Swift store signature, got: %v", err)
	}
}
