package capture

import (
	"encoding/json"
	"os"
	"path/filepath"

	"tapira/internal/home"
)

func (s *Store) marksPath() string { return filepath.Join(s.Dir, "marks.json") }

// SetMarks marks records, or takes their marks away. Unknown IDs are ignored.
func (s *Store) SetMarks(ids []int64, on bool) error {
	s.markMu.Lock()
	defer s.markMu.Unlock()
	ss := s.all()
	for _, id := range ids {
		if id >= 1 && id <= int64(len(ss)) {
			ss[id-1].marked.Store(on)
		}
	}
	s.version.Add(1)
	marked := []int64{}
	for i, sl := range ss {
		if sl.marked.Load() {
			marked = append(marked, int64(i+1))
		}
	}
	b, err := json.Marshal(marked)
	if err != nil {
		return err
	}
	return home.WriteAtomic(s.marksPath(), b)
}

// loadMarks restores them after a crash. They are not worth failing for.
func (s *Store) loadMarks() {
	b, err := os.ReadFile(s.marksPath())
	if err != nil {
		return
	}
	var ids []int64
	_ = json.Unmarshal(b, &ids)
	for _, id := range ids {
		if id >= 1 && id <= int64(len(s.slots)) {
			s.slots[id-1].marked.Store(true)
		}
	}
}
