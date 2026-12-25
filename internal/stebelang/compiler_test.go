package stebelang

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

func TestSyncUpsData(t *testing.T) {
	if _, err := exec.LookPath(tool("PROTOC", "protoc")); err != nil {
		t.Skip("requires protoc")
	}
	source := "../../lang/examples/syncups"
	work := t.TempDir()
	for _, name := range []string{"syncups.proto", "default_syncups.textproto"} {
		if err := copySource(source, work, name); err != nil {
			t.Fatal(err)
		}
	}
	sample := filepath.Join(work, "default_syncups.textproto")
	raw, err := os.ReadFile(sample)
	if err != nil {
		t.Fatal(err)
	}
	deps := dependencies{Schemas: []string{"syncups.proto"}}
	deps.Samples = append(deps.Samples, struct {
		Name, Message, Path string
		Exported            bool
	}{"defaultSyncUps", "SyncUpsCatalog", "default_syncups.textproto", true})
	for _, broken := range []string{
		strings.Replace(string(raw), `id: "eng"`, `id: "design"`, 1),
		strings.Replace(string(raw), "SYNC_UP_THEME_APP_ORANGE", "UNKNOWN_COLOUR", 1),
		strings.Replace(string(raw), "duration_minutes: 10", "duration_minutes: 5000000000", 1),
	} {
		if err := os.WriteFile(sample, []byte(broken), 0600); err != nil {
			t.Fatal(err)
		}
		if err := resolveContracts(work, work, work, deps); err == nil {
			t.Fatal("accepted invalid sample data")
		}
	}
}

func TestStageHandWrittenSwiftRejectsGeneratedCollisions(t *testing.T) {
	source := t.TempDir()
	swiftOut := t.TempDir()
	for _, generated := range []string{"SyncUpsFlow.swift", "StebeAppData.swift", "Application.swift"} {
		if err := os.WriteFile(filepath.Join(swiftOut, generated), []byte("// generated\n"), 0644); err != nil {
			t.Fatal(err)
		}
	}
	// Non-colliding app files including ExerciseView.swift must be staged cleanly.
	for _, okFile := range []string{"SyncUpsStore.swift", "ExerciseView.swift"} {
		if err := os.WriteFile(filepath.Join(source, okFile), []byte("// app\n"), 0644); err != nil {
			t.Fatal(err)
		}
	}
	if err := stageHandWrittenSwift(source, swiftOut); err != nil {
		t.Fatalf("unexpected error staging non-colliding files: %v", err)
	}
	if _, err := os.Stat(filepath.Join(swiftOut, "ExerciseView.swift")); err != nil {
		t.Fatalf("expected ExerciseView.swift to be copied, not skipped: %v", err)
	}

	// Colliding with generated Swift files must fail loudly.
	for _, collision := range []string{"SyncUpsFlow.swift", "StebeAppData.swift"} {
		badSrc := t.TempDir()
		if err := os.WriteFile(filepath.Join(badSrc, collision), []byte("// rogue override\n"), 0644); err != nil {
			t.Fatal(err)
		}
		err := stageHandWrittenSwift(badSrc, swiftOut)
		if err == nil || !strings.Contains(err.Error(), "collides with generated compiler output") {
			t.Fatalf("expected collision error for %s, got %v", collision, err)
		}
	}
}
