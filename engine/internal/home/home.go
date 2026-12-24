// Package home locates the per-user data directory.
package home

import (
	"os"
	"path/filepath"
)

// Dir returns the data directory, creating it with owner-only access.
func Dir() (string, error) {
	d := os.Getenv("MIDHOP_HOME")
	if d == "" {
		base, err := os.UserConfigDir()
		if err != nil {
			return "", err
		}
		d = filepath.Join(base, "midhop")
	}
	return d, os.MkdirAll(d, 0o700)
}

// WriteAtomic writes data durably: temp file, fsync, rename, fsync directory.
func WriteAtomic(path string, data []byte) error {
	dir := filepath.Dir(path)
	f, err := os.CreateTemp(dir, ".tmp-*") // CreateTemp uses mode 0600
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	if _, err = f.Write(data); err == nil {
		err = f.Sync()
	}
	if cerr := f.Close(); err == nil {
		err = cerr
	}
	if err != nil {
		return err
	}
	if err := os.Rename(f.Name(), path); err != nil {
		return err
	}
	SyncDir(dir)
	return nil
}

// SyncDir flushes a directory entry change. It is best effort, because Windows
// does not support syncing directories.
func SyncDir(dir string) {
	if d, err := os.Open(dir); err == nil {
		_ = d.Sync()
		_ = d.Close()
	}
}
