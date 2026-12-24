//go:build !windows

package engine

import (
	"path/filepath"
	"syscall"
	"testing"
	"time"

	"midhop/internal/rules"
)

func TestLocalPipeDoesNotHang(t *testing.T) {
	pipe := filepath.Join(t.TempDir(), "pipe")
	if err := syscall.Mkfifo(pipe, 0o600); err != nil {
		t.Fatal(err)
	}
	done := make(chan error, 1)
	go func() { _, err := new(Engine).openLocal(&rules.Rule{File: pipe}, nil); done <- err }()
	select {
	case err := <-done:
		if err == nil {
			t.Error("opened a pipe")
		}
	case <-time.After(2 * time.Second):
		t.Error("waits for the other end")
	}
}
