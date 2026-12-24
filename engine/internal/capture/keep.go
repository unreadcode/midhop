package capture

import (
	"bufio"
	"encoding/json"
	"os"
	"path/filepath"

	"midhop/internal/home"
)

// Keep leaves the session to the next engine, without the records up to after,
// which the user has cleared, and with no more than the last limit of the
// others. Marked ones always stay. They are numbered anew, so that a session
// that goes on for years does not grow. Call it after Close.
func (s *Store) Keep(after int64, limit int) error {
	all := s.all()
	if after > int64(len(all)) {
		after = 0 // of another session
	}
	var ids []int64 // newest first
	for i := len(all) - 1; i >= 0; i-- {
		st, id := all[i].state.Load(), int64(i+1)
		if st.gone || st.tx != nil { // the disk does not have it
			continue
		}
		if all[i].marked.Load() {
			ids = append(ids, id)
		} else if id > after && limit > 0 {
			ids, limit = append(ids, id), limit-1
		}
	}
	if len(ids) == 0 {
		return s.Remove()
	}
	if err := s.renumber(all, ids); err != nil {
		return err
	}
	o := readOwner(s.Dir)
	o.Managed, o.Kept = true, true
	return s.mark(o)
}

func (s *Store) renumber(all []*slot, ids []int64) error {
	path := filepath.Join(s.Dir, "index.jsonl")
	old, err := os.Open(path)
	if err != nil {
		return err
	}
	defer old.Close()
	f, err := os.OpenFile(path+".new", os.O_CREATE|os.O_TRUNC|os.O_WRONLY, 0o600)
	if err != nil {
		return err
	}
	defer os.Remove(f.Name()) // unless it has got its name
	defer f.Close()
	w := bufio.NewWriterSize(f, 1<<20)
	used, marked := map[int]bool{}, []int64{}
	for i := range ids {
		id := ids[len(ids)-1-i]
		st := all[id-1].state.Load()
		b := make([]byte, st.n)
		if _, err := old.ReadAt(b, st.off); err != nil {
			return err
		}
		var r Record
		if err := json.Unmarshal(b, &r); err != nil {
			return err
		}
		r.ID = int64(i + 1)
		if all[id-1].marked.Load() {
			marked = append(marked, r.ID)
		}
		for _, body := range []*Body{&r.Req, &r.Resp} {
			for _, e := range body.Extents {
				used[e.Seg] = true
			}
		}
		if b, err = json.Marshal(&r); err != nil {
			return err
		}
		if _, err := w.Write(append(b, '\n')); err != nil {
			return err
		}
	}
	if err := w.Flush(); err != nil {
		return err
	}
	if err := f.Close(); err != nil {
		return err
	}
	b, err := json.Marshal(marked)
	if err != nil {
		return err
	}
	old.Close() // Windows does not replace an open file
	if err := os.Rename(f.Name(), path); err != nil {
		return err
	}
	if err := home.WriteAtomic(s.marksPath(), b); err != nil {
		return err
	}
	for n := range s.sizes {
		if !used[n] {
			_ = os.Remove(s.segPath(n)) // one that is being read goes the next time
		}
	}
	return nil
}
