package main

import (
	"os"
	"path/filepath"
	"testing"
)

func TestResolveConnectBackTokenReadsAndDeletesFile(t *testing.T) {
	path := filepath.Join(t.TempDir(), "ipc.tok")
	if err := os.WriteFile(path, []byte("secret-token-123\n"), 0o600); err != nil {
		t.Fatalf("write temp token: %v", err)
	}
	empty := ""
	got, err := resolveConnectBackToken(&path, &empty)
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if got != "secret-token-123" {
		t.Fatalf("unexpected token: %q", got)
	}
	if _, err := os.Stat(path); !os.IsNotExist(err) {
		t.Fatalf("expected token file to be deleted after read, stat err=%v", err)
	}
}

func TestResolveConnectBackTokenLegacyAndMissing(t *testing.T) {
	empty := ""
	legacy := "legacy-tok"
	got, err := resolveConnectBackToken(&empty, &legacy)
	if err != nil || got != "legacy-tok" {
		t.Fatalf("expected legacy token, got %q err=%v", got, err)
	}
	if _, err := resolveConnectBackToken(&empty, &empty); err == nil {
		t.Fatal("expected error when neither token file nor legacy token is set")
	}
}
