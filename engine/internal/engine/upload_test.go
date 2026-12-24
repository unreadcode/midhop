package engine

import (
	"crypto/sha256"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"testing"
	"time"

	"midhop/internal/capture"
)

func TestReplayFiles(t *testing.T) {
	l := newLab(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		h := sha256.New()
		n, _ := io.Copy(h, r.Body)
		fmt.Fprintf(w, "%d %d %x", r.ContentLength, n, h.Sum(nil))
	}), true, true, capture.DefaultLimits)
	dir := t.TempDir()
	big, empty := filepath.Join(dir, "big.bin"), filepath.Join(dir, "empty")
	data := make([]byte, 5<<20)
	for i := range data {
		data[i] = byte(i * i >> 7)
	}
	if err := os.WriteFile(big, data, 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(empty, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	all := append(append([]byte("before\r\n"), data...), "\r\nafter"...)
	want := fmt.Sprintf("%d %d %x", len(all), len(all), sha256.Sum256(all))
	for _, http1 := range []bool{true, false} {
		id, err := l.e.Replay(t.Context(), Replay{Method: "POST", URL: "https://example.com/up", HTTP1: http1,
			Parts: []Part{{Text: "before\r\n"}, {File: empty}, {File: big}, {Text: "\r\nafter"}}})
		if err != nil {
			t.Fatal(err)
		}
		got := ""
		for end := time.Now().Add(10 * time.Second); got == "" && time.Now().Before(end); time.Sleep(5 * time.Millisecond) {
			if rec, done, _ := l.e.Store.Get(id); done && rec.Resp.Size > 0 && rec.Resp.Stored == rec.Resp.Size {
				f := rec.Resp.Open(l.e.Store.Dir)
				b, _ := io.ReadAll(f)
				f.Close()
				got = string(b)
			}
		}
		if got != want {
			t.Errorf("HTTP/1 %v: got %q, want %q", http1, got, want)
		}
	}
	before := l.e.Store.Count()
	for _, path := range []string{"big.bin", dir, filepath.Join(dir, "none")} {
		if _, err := l.e.Replay(t.Context(), Replay{Method: "POST", URL: "https://example.com/up", Parts: []Part{{File: path}}}); err == nil {
			t.Errorf("%s was sent", path)
		}
	}
	if l.e.Store.Count() != before {
		t.Error("something was sent without its file")
	}
}
