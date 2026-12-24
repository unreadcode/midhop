package capture

import (
	"fmt"
	"slices"
	"testing"
	"time"
)

func TestPercentiles(t *testing.T) {
	upTo := func(n int) (out []int64) {
		for i := range n {
			out = append(out, int64(i+1))
		}
		return out
	}
	for _, c := range []struct {
		in          []int64
		median, p95 int64
	}{
		{nil, 0, 0},
		{[]int64{7}, 7, 7},
		{[]int64{10, 20}, 15, 20},
		{[]int64{1, 2, 90}, 2, 90},
		{upTo(19), 10, 19},
		{upTo(20), 10, 19}, // one of twenty is slower
		{upTo(100), 50, 95},
		{upTo(101), 51, 96},
	} {
		if m, p := median(c.in), percentile(c.in, .95); m != c.median || p != c.p95 {
			t.Errorf("%d numbers: %d and %d, want %d and %d", len(c.in), m, p, c.median, c.p95)
		}
	}
}

// ended adds a finished record that took a given time.
func ended(s *Store, kind, url string, took int64, edit func(*Record)) *Tx {
	tx := s.Begin(kind, "c", "GET", url)
	if edit != nil {
		tx.Edit(edit)
	}
	tx.End(nil)
	s.ending.Wait()
	// The time is measured, so it is put in place afterwards.
	sl := s.all()[tx.ID()-1]
	for sl.state.Load().tx != nil {
		time.Sleep(100 * time.Microsecond)
	}
	st := *sl.state.Load()
	st.sum.Duration = took
	sl.state.Store(&st)
	return tx
}

func TestStats(t *testing.T) {
	s, err := Open(t.TempDir(), DefaultLimits)
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	answer := func(app string, status int, typ string, sent, got int64) func(*Record) {
		return func(r *Record) {
			r.App, r.Status, r.RespHeader = app, status, "Content-Type: "+typ+"\r\n"
			r.Req.Size, r.Resp.Size = sent, got
		}
	}
	ended(s, "http", "https://a.test/v1/?q=1", 100, answer("x", 200, "application/json; charset=utf-8", 1, 10))
	ended(s, "http", "https://a.test:443/v1?q=2", 300, answer("x", 404, "Application/JSON", 2, 20))
	ended(s, "http", "https://a.test/v1/items", 50, answer("y", 200, "image/png", 0, 5))
	// It went wrong without a status that says so.
	ended(s, "http", "https://b.test", 1000, func(r *Record) { r.App, r.Error = "y", "refused" })
	ended(s, "websocket", "https://a.test/ws", 9e9, answer("x", 101, "", 7, 7))
	ended(s, "http", "https://a.test/live", 9e9, answer("x", 200, "text/event-stream", 0, 3))
	ended(s, "tunnel", "c.test:443", 9e9, nil)
	open := s.Begin("http", "c", "GET", "https://a.test/v1")
	open.Edit(answer("x", 500, "application/json", 0, 0))
	defer open.End(nil)

	all := Stat{"", "", 8, 3, 45, 10, 4, 200, 1000, 1450}
	for _, c := range []struct {
		by   string
		f    Filter
		want []Stat
	}{
		{"host", Filter{}, []Stat{
			all,
			{"a.test", "", 6, 2, 45, 10, 3, 100, 300, 450},
			{"b.test", "", 1, 1, 0, 0, 1, 1000, 1000, 1000},
			{"c.test:443", "", 1, 0, 0, 0, 0, 0, 0, 0},
		}},
		{"path", Filter{Host: "a.test", Path: "/v1"}, []Stat{
			{"", "", 4, 2, 35, 3, 3, 100, 300, 450},
			{"a.test", "/v1", 3, 2, 30, 3, 2, 200, 300, 400},
			{"a.test", "/v1/items", 1, 0, 5, 0, 1, 50, 50, 50},
		}},
		{"app", Filter{}, []Stat{
			all,
			{"x", "", 5, 2, 40, 10, 2, 200, 300, 400},
			{"y", "", 2, 1, 5, 0, 2, 525, 1000, 1050},
			{"", "", 1, 0, 0, 0, 0, 0, 0, 0},
		}},
		{"type", Filter{Only: "error"}, []Stat{
			{"", "", 3, 3, 20, 2, 2, 650, 1000, 1300},
			{"application/json", "", 2, 2, 20, 2, 1, 300, 300, 300},
			{"", "", 1, 1, 0, 0, 1, 1000, 1000, 1000},
		}},
		{"type", Filter{Terms: where(t, "path contains items")}, []Stat{
			{"", "", 1, 0, 5, 0, 1, 50, 50, 50},
			{"image/png", "", 1, 0, 5, 0, 1, 50, 50, 50},
		}},
		{"app", Filter{App: "y", After: 3}, []Stat{
			{"", "", 1, 1, 0, 0, 1, 1000, 1000, 1000},
			{"y", "", 1, 1, 0, 0, 1, 1000, 1000, 1000},
		}},
		{"host", Filter{After: 99}, []Stat{{}}},
	} {
		got, ok := s.Stats(c.f, c.by)
		if rows := append([]Stat{got.Total}, got.Rows...); !ok || !slices.Equal(rows, c.want) || got.Rest != 0 {
			t.Errorf("by %s, %+v:\n got %+v\nwant %+v", c.by, c.f, rows, c.want)
		}
	}
	if _, ok := s.Stats(Filter{}, "nonsense"); ok {
		t.Error("an unknown group was accepted")
	}
	if err := s.SetMarks([]int64{1}, true); err != nil {
		t.Fatal(err)
	}
	if got, _ := s.Stats(Filter{Marked: true, After: 99}, "host"); got.Total.Count != 1 {
		t.Errorf("marked: %+v", got)
	}
}

// What does not fit is counted, and still part of the total.
func TestStatsAreLimited(t *testing.T) {
	s, err := Open(t.TempDir(), DefaultLimits)
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	for i := range maxStats + 20 {
		s.Begin("http", "c", "GET", fmt.Sprintf("https://a.test/%d", i)).End(nil)
	}
	s.Begin("http", "c", "GET", "https://a.test/519").End(nil)
	got, _ := s.Stats(Filter{}, "path")
	if len(got.Rows) != maxStats || got.Rest != 20 || got.Total.Count != maxStats+21 || got.Rows[0].Path != "/519" {
		t.Errorf("%d rows, %d left out, first %+v, total %+v", len(got.Rows), got.Rest, got.Rows[0], got.Total)
	}
}

func BenchmarkStats(b *testing.B) {
	s, err := Open(b.TempDir(), DefaultLimits)
	if err != nil {
		b.Fatal(err)
	}
	defer s.Close()
	for i := range 100_000 {
		s.Begin("http", "c", "GET", fmt.Sprintf("https://host%d.example.com/v1/some/longer/path/%d?with=parameters", i%50, i)).End(nil)
	}
	s.ending.Wait()
	for s.all()[99_999].state.Load().tx != nil {
		time.Sleep(time.Millisecond)
	}
	b.Run("groups", func(b *testing.B) { // for comparison
		for b.Loop() {
			s.Groups(Filter{})
		}
	})
	for _, by := range []string{"host", "path", "app", "type"} {
		b.Run(by, func(b *testing.B) {
			for b.Loop() {
				s.Stats(Filter{}, by)
			}
		})
	}
}
