package capture

import (
	"context"
	"os"
	"path/filepath"
	"testing"
)

// Windows does not remove a file that another program reads, such as
// "midhop show" in a pager. A directory with something in it stays as well.
func hold(t *testing.T, path string) (release func()) {
	t.Helper()
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	inside := filepath.Join(path, "x")
	if err := os.MkdirAll(inside, 0o700); err != nil {
		t.Fatal(err)
	}
	return func() {
		if err := os.Remove(inside); err != nil {
			t.Fatal(err)
		}
	}
}

func TestSegmentThatStays(t *testing.T) {
	s := &Store{Dir: t.TempDir(), lim: Limits{Segment: 10, Total: 50}, sizes: map[int]int64{}}
	if err := s.rotate(); err != nil {
		t.Fatal(err)
	}
	defer func() { s.seg.Close() }()
	store := func(n int) {
		for range n {
			s.write(item{tx: &Tx{s: s}, data: []byte("0123456789")})
		}
	}
	store(2)
	release := hold(t, s.segPath(1))
	store(8)
	if _, err := os.Stat(s.segPath(1)); err != nil {
		t.Fatal("this test has to keep it there:", err)
	}
	if all, _ := filepath.Glob(filepath.Join(s.Dir, "segment-*")); len(all) != 5 {
		t.Errorf("%d segments, but the others have to make room for it", len(all))
	}
	if s.diskErr != nil {
		t.Error("nothing was lost, but it says:", s.diskErr)
	}
	release()
	store(1)
	if _, err := os.Stat(s.segPath(1)); !os.IsNotExist(err) {
		t.Error("it is still there, although nothing holds it any more:", err)
	}
	if s.total != 50 || len(s.sizes) != 5 {
		t.Errorf("%d bytes in %v", s.total, s.sizes)
	}
	// Somebody else may have removed one.
	if err := os.Remove(s.segPath(s.segNo - 4)); err != nil {
		t.Fatal(err)
	}
	store(1)
	if s.total != 50 || len(s.sizes) != 5 || s.diskErr != nil {
		t.Errorf("%d bytes in %v: %v", s.total, s.sizes, s.diskErr)
	}
}

func TestKeepWithSegmentThatStays(t *testing.T) {
	lim := DefaultLimits
	lim.Segment = 10
	s, err := Open(t.TempDir(), lim)
	if err != nil {
		t.Fatal(err)
	}
	for range 3 {
		if _, err := s.Import(context.Background(), Record{Kind: "http", URL: "http://a.test/"}, nil, []byte("0123456789")); err != nil {
			t.Fatal(err)
		}
	}
	if err := s.Close(); err != nil {
		t.Fatal(err)
	}
	hold(t, s.segPath(1))
	if err := s.Keep(0, 1); err != nil {
		t.Error(err)
	}
	if !readOwner(s.Dir).Kept {
		t.Error("the session does not go on")
	}
	if _, err := os.Stat(s.segPath(2)); !os.IsNotExist(err) {
		t.Error("the others that nobody needs have to go:", err)
	}
}

// A marked record outlives its body. What comes later must not get the number
// of the segment that the body was in.
func TestBodyThatIsGone(t *testing.T) {
	lim := Limits{Queue: 1 << 20, Body: 1 << 20, Segment: 10, Total: 30}
	s, err := Open(t.TempDir(), lim)
	if err != nil {
		t.Fatal(err)
	}
	add := func(body string) {
		t.Helper()
		if _, err := s.Import(context.Background(), Record{Kind: "http", URL: "http://a.test/"}, nil, []byte(body)); err != nil {
			t.Fatal(err)
		}
	}
	add("MARKEDMARK")
	for range 6 {
		add("0123456789")
	}
	if err := s.SetMarks([]int64{1}, true); err != nil {
		t.Fatal(err)
	}
	if err := s.Close(); err != nil {
		t.Fatal(err)
	}
	if err := s.Keep(7, 1000); err != nil {
		t.Fatal(err)
	}
	if s, err = Reopen(s.Dir, lim); err != nil {
		t.Fatal(err)
	}
	add("NEWTRAFFIC")
	if err := s.Close(); err != nil {
		t.Fatal(err)
	}
	if got := body(t, s, 1); got != "" {
		t.Errorf("the marked one shows %q", got)
	}
	if got := body(t, s, 2); got != "NEWTRAFFIC" {
		t.Errorf("%q", got)
	}
}
