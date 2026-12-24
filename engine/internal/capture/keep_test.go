package capture

import (
	"context"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestKeep(t *testing.T) {
	root := t.TempDir()
	lim := DefaultLimits
	lim.Segment = 10 // one body for each
	s, err := Open(root, lim)
	if err != nil {
		t.Fatal(err)
	}
	if err := s.Mark("addr", "id", true); err != nil {
		t.Fatal(err)
	}
	more := func(names ...string) {
		t.Helper()
		for _, n := range names {
			if _, err := s.Import(context.Background(), Record{Kind: "http", URL: "http://a.test/" + n}, nil, []byte("body of "+n)); err != nil {
				t.Fatal(err)
			}
		}
	}
	// again ends the session, continues it, and tells what is in it.
	again := func(after int64, limit int) string {
		t.Helper()
		dir := s.Dir
		if err := s.Close(); err != nil {
			t.Fatal(err)
		}
		if err := s.Keep(after, limit); err != nil {
			t.Fatal(err)
		}
		if got := Crashed(root, func(string, string) bool { return false }); got != dir {
			t.Fatalf("%q is to go on, not %q", got, dir)
		}
		if s, err = Reopen(dir, lim); err != nil || !s.Kept() {
			t.Fatal(err)
		}
		var out []string
		for id := int64(1); id <= int64(s.Count()); id++ {
			r, done, err := s.Get(id)
			if err != nil || !done || r.ID != id {
				t.Fatal(id, r.ID, done, err)
			}
			f := r.Resp.Open(dir)
			b, err := io.ReadAll(f)
			f.Close()
			name := strings.TrimPrefix(r.URL, "http://a.test/")
			if err != nil || string(b) != "body of "+name {
				t.Errorf("%s: %q %v", name, b, err)
			}
			if s.slots[id-1].marked.Load() {
				name += "*"
			}
			out = append(out, name)
		}
		return strings.Join(out, " ")
	}
	more("a", "b", "c", "d", "e")
	s.Begin("http", "", "GET", "http://a.test/running")
	if err := s.SetMarks([]int64{2}, true); err != nil {
		t.Fatal(err)
	}
	if got := again(3, 100); got != "b* d e" {
		t.Errorf("%q", got)
	}
	segs, _ := filepath.Glob(filepath.Join(s.Dir, "segment-*"))
	if len(segs) != 4 { // three, and a new one to go on with
		t.Errorf("%v", segs)
	}
	more("f", "g")
	if got := again(0, 2); got != "b* f g" {
		t.Errorf("%q", got)
	}
	if got := again(99, 100); got != "b* f g" {
		t.Errorf("%q", got)
	}
	// Whoever crashes after that says so again.
	if err := s.Mark("addr", "id", true); err != nil || readOwner(s.Dir).Kept {
		t.Error(err)
	}
	if err := s.SetMarks([]int64{1}, false); err != nil {
		t.Fatal(err)
	}
	s.Close()
	if err := s.Keep(3, 100); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(s.Dir); !os.IsNotExist(err) {
		t.Error("a session without records is still there", err)
	}
}

func BenchmarkKeep(b *testing.B) {
	for b.Loop() {
		s, err := Open(b.TempDir(), DefaultLimits)
		if err != nil {
			b.Fatal(err)
		}
		head := strings.Repeat("X-Header: some value that is there\r\n", 40)
		for i := range 50_001 {
			_, _ = s.Import(context.Background(), Record{Kind: "http", URL: fmt.Sprint("http://a.test/", i), ReqHeader: head, RespHeader: head}, nil, nil)
		}
		s.Close()
		b.ResetTimer()
		if err := s.Keep(0, 50_000); err != nil {
			b.Fatal(err)
		}
	}
}
