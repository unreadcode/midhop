package capture

import (
	"fmt"
	"runtime"
	"strings"
	"testing"
	"time"
)

// Transactions that end right before the store closes, as they do when the
// engine shuts down, must still reach the index with their bodies.
func TestCloseKeepsEndedTransactions(t *testing.T) {
	for range 50 {
		s, err := Open(t.TempDir(), DefaultLimits)
		if err != nil {
			t.Fatal(err)
		}
		const n = 10
		for range n {
			tx := s.Begin("http", "client", "GET", "http://example.com/")
			_, _ = tx.RespBody().Write([]byte("hello"))
			tx.End(nil)
		}
		if err := s.Close(); err != nil {
			t.Fatal(err)
		}
		rs, err := Read(s.Dir)
		if err != nil {
			t.Fatal(err)
		}
		if len(rs) != n {
			t.Fatalf("kept %d of %d records", len(rs), n)
		}
		for _, r := range rs {
			if r.Resp.Stored != 5 {
				t.Fatalf("record %d stored %d of 5 body bytes", r.ID, r.Resp.Stored)
			}
		}
	}
}

// The list keeps a summary of every record in memory, and nothing more: a
// string cut out of a header would keep all of the header.
func TestSummariesAreSmall(t *testing.T) {
	s, err := Open(t.TempDir(), DefaultLimits)
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	heap := func() uint64 {
		var m runtime.MemStats
		runtime.GC()
		runtime.GC()
		runtime.ReadMemStats(&m)
		return m.HeapAlloc
	}
	written := func() {
		t.Helper()
		for i := 0; ; i++ {
			if all := s.all(); all[len(all)-1].state.Load().tx == nil {
				return
			} else if i == 5000 {
				t.Fatal("not written")
			}
			time.Sleep(time.Millisecond)
		}
	}
	const n = 5000
	before := heap()
	for i := range n {
		url := fmt.Sprintf("https://api.example.com/v1/items/%d", i)
		tx := s.Begin("http", "127.0.0.1:1", "GET", url)
		tx.Edit(func(r *Record) {
			r.Status, r.Proto = 200, "HTTP/1.1"
			r.RespHeader = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nX-Long: " + strings.Repeat("x", 4000) + "\r\n\r\n"
		})
		tx.End(nil)
		// Each one that waits for the writer has a goroutine, and the runtime
		// keeps what it needed for the most there ever were. A slow disk would
		// count as memory of the records.
		if i%100 == 99 {
			written()
		}
	}
	if each := (heap() - before) / n; each > 600 {
		t.Errorf("%d bytes for each record", each)
	}
	if page, _ := s.List(Filter{Only: "json"}, 0, 1); len(page) != 1 || page[0].Type != "application/json" {
		t.Errorf("%+v", page)
	}
}
