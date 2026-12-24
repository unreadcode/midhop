package capture

import (
	"bufio"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
)

var errDamaged = errors.New("the index of the session is damaged")

// View opens a session for reading only, also while an engine writes to it.
// It holds what had ended by now. There is nothing to close, and it must not
// be written to.
func View(dir string) (*Store, error) {
	f, err := os.Open(filepath.Join(dir, "index.jsonl"))
	if err != nil {
		return nil, err
	}
	defer f.Close()
	s := &Store{Dir: dir}
	if err := s.readIndex(f); err != nil {
		return nil, err
	}
	s.loadMarks()
	return s, nil
}

// readIndex takes in the summaries, up to a last line that is not complete:
// a crash can leave one, or the writer is in the middle of it. Any other line
// that cannot be read is errDamaged. s.idxOff is the end of what was read.
func (s *Store) readIndex(idx io.Reader) error {
	br := bufio.NewReaderSize(idx, 1<<20)
	for {
		line, err := br.ReadBytes('\n')
		if errors.Is(err, io.EOF) {
			return nil
		}
		if err != nil {
			return err
		}
		var r Record
		if json.Unmarshal(line, &r) != nil || r.ID < 1 {
			return errDamaged
		}
		for int64(len(s.slots)) < r.ID {
			sl := new(slot)
			sl.state.Store(&state{gone: true})
			s.slots = append(s.slots, sl)
		}
		s.slots[r.ID-1].state.Store(&state{sum: r.summary(true).pack(), off: s.idxOff, n: len(line) - 1})
		s.idxOff += int64(len(line))
		// Its body may be gone, but what comes next must not take its place.
		for _, b := range []*Body{&r.Req, &r.Resp} {
			for _, e := range b.Extents {
				s.segNo = max(s.segNo, e.Seg)
			}
		}
	}
}
