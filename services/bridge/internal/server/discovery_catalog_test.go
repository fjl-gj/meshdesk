package server

import (
	"fmt"
	"os"
	"path/filepath"
	"testing"
)

func TestCatalogIncludesOlderSessionsWithoutGrantingBrain(t *testing.T) {
	s, _, _, _, _ := newPolicyFixture(t)
	s.brainDir = filepath.Join(t.TempDir(), "brain")
	for i := 0; i < 65; i++ {
		dir := filepath.Join(s.brainDir, fmt.Sprintf("item%03d", i), ".system_generated", "logs")
		if err := os.MkdirAll(dir, 0700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(dir, "transcript.jsonl"), []byte("{}\n"), 0600); err != nil {
			t.Fatal(err)
		}
	}
	if err := s.setSessionAccess("chat"); err != nil {
		t.Fatal(err)
	}
	if rows := s.listMergedSessions(); len(rows) != 65 {
		t.Fatalf("catalog truncated to %d", len(rows))
	}
	if dirs := s.autoSessionDirs(); len(dirs) != 0 {
		t.Fatalf("granted transcript storage as a project: %v", dirs)
	}
	if d, ok := s.loadAnySession("agy_item000"); !ok || d.Workdir != "" {
		t.Fatalf("unexpected detail workspace: %+v", d)
	}
}
