package capture

import (
	"errors"
	"os"
	"path/filepath"
	"testing"
)

func TestView(t *testing.T) {
	s, err := Open(t.TempDir(), DefaultLimits)
	if err != nil {
		t.Fatal(err)
	}
	a, b := s.Begin("http", "", "GET", "http://a.test/"), s.Begin("http", "", "GET", "http://b.test/")
	b.End(nil) // ends first
	a.End(nil)
	s.Begin("http", "", "GET", "http://runs.test/")
	s.Close()
	path := filepath.Join(s.Dir, "index.jsonl")
	whole, _ := os.ReadFile(path)
	write := func(tail string) {
		if err := os.WriteFile(path, append(append([]byte{}, whole...), tail...), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	const half = `{"id":3,"url":"http://c.t`
	write(half) // the writer is in the middle of a line
	v, err := View(s.Dir)
	if err != nil {
		t.Fatal(err)
	}
	if list, n := v.List(Filter{}, 0, 10); n != 2 || list[0].URL != "http://a.test/" || list[1].URL != "http://b.test/" {
		t.Errorf("%+v", list)
	}
	if r, done, err := v.Get(2); err != nil || !done || r.URL != "http://b.test/" {
		t.Error(r, done, err)
	}
	if now, _ := os.ReadFile(path); string(now) != string(whole)+half {
		t.Error("looking at a session has changed it")
	}
	write("nonsense\n")
	if _, err := View(s.Dir); !errors.Is(err, errDamaged) {
		t.Error(err)
	}
}
