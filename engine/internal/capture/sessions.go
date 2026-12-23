package capture

import (
	"encoding/json"
	"os"
	"path/filepath"
	"sort"
	"time"

	"tapira/internal/home"
)

// owner is written into a session while an engine uses it. A session that
// still has one although its engine is gone was left by a crash.
type owner struct {
	Addr    string `json:"addr"`
	ID      string `json:"id"`
	Managed bool   `json:"managed"`        // belongs to the app, not to a command
	Kept    bool   `json:"kept,omitempty"` // left behind on purpose
}

const marker = "running.json"

// Mark notes which engine uses the session.
func (s *Store) Mark(addr, id string, managed bool) error {
	return s.mark(owner{Addr: addr, ID: id, Managed: managed})
}

func (s *Store) mark(o owner) error {
	b, err := json.Marshal(o)
	if err != nil {
		return err
	}
	return home.WriteAtomic(filepath.Join(s.Dir, marker), b)
}

func readOwner(dir string) (o owner) {
	if b, err := os.ReadFile(filepath.Join(dir, marker)); err == nil {
		_ = json.Unmarshal(b, &o)
	}
	return o
}

// Kept reports whether the session was continued after an orderly end, and
// not after a crash.
func (s *Store) Kept() bool { return s.kept }

// Unmark is for an orderly end. Call it after Close.
func (s *Store) Unmark() error { return os.Remove(filepath.Join(s.Dir, marker)) }

// Remove deletes a session for good. Call it after Close.
func (s *Store) Remove() error { return os.RemoveAll(s.Dir) }

// Crashed returns the newest session that an app's engine left behind, or "".
func Crashed(root string, alive func(addr, id string) bool) string {
	for _, ss := range sessions(root) {
		if o := ss.owner; o != nil && o.Managed && !alive(o.Addr, o.ID) {
			return ss.dir
		}
	}
	return ""
}

// Prune deletes the oldest sessions until the rest fits into limit bytes. It
// spares the newest one, sessions in use and those that may be about to be.
func Prune(root string, limit int64, alive func(addr, id string) bool) error {
	var total int64
	for i, ss := range sessions(root) { // newest first
		if total += ss.size; i == 0 || total <= limit || time.Since(ss.changed) < time.Minute {
			continue
		}
		if o := ss.owner; o != nil && alive(o.Addr, o.ID) {
			continue
		}
		if err := os.RemoveAll(ss.dir); err != nil {
			return err
		}
		total -= ss.size
	}
	return nil
}

type session struct {
	dir     string
	size    int64
	changed time.Time
	owner   *owner
}

// sessions lists what is under root, newest first. Anything that does not
// look like a session is left out.
func sessions(root string) (out []session) {
	es, err := os.ReadDir(root)
	if err != nil {
		return nil
	}
	for _, e := range es {
		dir := filepath.Join(root, e.Name())
		if _, err := time.Parse("20060102-150405.000000", e.Name()); err != nil || !e.IsDir() {
			continue
		}
		s := session{dir: dir}
		files, _ := os.ReadDir(dir)
		for _, f := range files {
			if fi, err := f.Info(); err == nil {
				s.size += fi.Size()
				if fi.ModTime().After(s.changed) {
					s.changed = fi.ModTime()
				}
			}
		}
		if b, err := os.ReadFile(filepath.Join(dir, marker)); err == nil {
			o := new(owner)
			if json.Unmarshal(b, o) == nil {
				s.owner = o
			}
		}
		out = append(out, s)
	}
	sort.Slice(out, func(i, j int) bool { return out[i].dir > out[j].dir })
	return out
}
