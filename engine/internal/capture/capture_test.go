package capture

import "testing"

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
