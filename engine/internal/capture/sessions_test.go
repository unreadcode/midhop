package capture

import (
	"io"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func write(s *Store, body string) {
	tx := s.Begin("http", "c", "GET", "https://a.test/"+body)
	_, _ = tx.RespBody().Write([]byte(body))
	tx.End(nil)
}

func body(t *testing.T, s *Store, id int64) string {
	t.Helper()
	r, _, err := s.Get(id)
	if err != nil {
		t.Fatal(err)
	}
	f := r.Resp.Open(s.Dir)
	defer f.Close()
	b, _ := io.ReadAll(f)
	return string(b)
}

// What an engine leaves behind when it is killed can be continued: finished
// records stay, the one that was running and a half-written line go.
func TestReopen(t *testing.T) {
	s, err := Open(t.TempDir(), DefaultLimits)
	if err != nil {
		t.Fatal(err)
	}
	write(s, "one")
	s.Begin("http", "c", "GET", "https://a.test/running")
	write(s, "three")
	if err := s.Close(); err != nil {
		t.Fatal(err)
	}
	f, _ := os.OpenFile(filepath.Join(s.Dir, "index.jsonl"), os.O_APPEND|os.O_WRONLY, 0)
	_, _ = f.WriteString(`{"id":4,"url":"cut`)
	f.Close()

	for round := range 2 { // also after a second crash
		s, err = Reopen(s.Dir, DefaultLimits)
		if err != nil {
			t.Fatal(err)
		}
		want := 2 + round
		if page, total := s.List(Filter{}, 0, 10); total != want || page[1].ID != 3 {
			t.Fatalf("round %d: %d records, %+v", round, total, page)
		}
		if body(t, s, 1) != "one" || body(t, s, 3) != "three" {
			t.Error("bodies lost")
		}
		if _, _, err := s.Get(2); err != ErrNoRecord {
			t.Error("the running one came back:", err)
		}
		write(s, "new")
		if err := s.Close(); err != nil {
			t.Fatal(err)
		}
		if got := body(t, s, int64(4+round)); got != "new" {
			t.Errorf("round %d: %q", round, got)
		}
	}
	if rs, err := Read(s.Dir); err != nil || len(rs) != 4 {
		t.Error(len(rs), err)
	}
}

func TestCrashedAndPrune(t *testing.T) {
	root := t.TempDir()
	dead := func(string, string) bool { return false }
	leave := func(name string, managed bool, size int, age time.Duration) string {
		dir := filepath.Join(root, name)
		_ = os.Mkdir(dir, 0o700)
		s := &Store{Dir: dir}
		if err := s.Mark("127.0.0.1:1", name, managed); err != nil {
			t.Fatal(err)
		}
		_ = os.WriteFile(filepath.Join(dir, "segment-0001.blob"), make([]byte, size), 0o600)
		old := time.Now().Add(-age)
		for _, f := range []string{marker, "segment-0001.blob"} {
			_ = os.Chtimes(filepath.Join(dir, f), old, old)
		}
		return dir
	}
	a := leave("20260101-000000.000000", true, 1000, time.Hour)
	b := leave("20260102-000000.000000", true, 1000, time.Hour)
	c := leave("20260103-000000.000000", false, 1000, time.Hour)
	other := filepath.Join(root, "notes")
	_ = os.Mkdir(other, 0o700)
	if got := Crashed(root, dead); got != b {
		t.Errorf("got %s", got)
	}
	if got := Crashed(root, func(string, string) bool { return true }); got != "" {
		t.Errorf("a running session counts as crashed: %s", got)
	}
	if err := Prune(root, 2500, func(_, id string) bool { return id == filepath.Base(a) }); err != nil {
		t.Fatal(err)
	}
	for _, d := range []string{a, b, c, other} {
		if _, err := os.Stat(d); err != nil {
			t.Error("deleted too much:", err)
		}
	}
	if err := Prune(root, 2500, dead); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(a); err == nil {
		t.Error("the oldest was kept")
	}
	if _, err := os.Stat(b); err != nil {
		t.Error("deleted too much:", err)
	}
	_ = leave("20260104-000000.000000", true, 5000, 0)
	if err := Prune(root, 100, dead); err != nil {
		t.Fatal(err)
	}
	if es, _ := os.ReadDir(root); len(es) != 2 { // the fresh one and "notes"
		t.Error(es)
	}
}

func TestPruneKeepsTheNewest(t *testing.T) {
	root := t.TempDir()
	dir := filepath.Join(root, "20260101-000000.000000")
	_ = os.Mkdir(dir, 0o700)
	_ = os.WriteFile(filepath.Join(dir, "index.jsonl"), make([]byte, 100), 0o600)
	old := time.Now().Add(-time.Hour)
	_ = os.Chtimes(filepath.Join(dir, "index.jsonl"), old, old)
	if err := Prune(root, 10, func(string, string) bool { return false }); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(dir); err != nil {
		t.Error(err)
	}
}
