package capture

import (
	"bytes"
	"compress/gzip"
	"context"
	"fmt"
	"strings"
	"sync"
	"testing"
	"time"
)

func TestParse(t *testing.T) {
	sum := &Summary{ID: 1, Method: "POST", URL: "https://API.example.com:8443/v1/Users?q=a,b&t=x:y", Proto: "HTTP/2.0", Status: 404,
		Type: "application/json", RespSize: 20480, Duration: 1_500_000, Done: true, App: "Google Chrome", Changed: true}
	for q, want := range map[string]bool{
		"":                              true,
		"users":                         true,
		"POST users":                    true,
		`"post https://api"`:            true,
		"users nope":                    false,
		"-nope":                         true,
		"-users":                        false,
		"404":                           true,
		"q=a,b":                         true,
		"t=x:y":                         true,
		"https://api.example.com:8443/": true,
		"example.com:8443":              true,
		"host:example":                  true,
		"host:=example.com":             false,
		"host:=api.example.com:8443":    true,
		"-host:=api.example.com:8443":   false,
		"host:other,example":            true,
		"host:users":                    false,
		"path:/v1":                      true,
		"path:example":                  false,
		"url:HTTPS":                     true,
		"type:json":                     true,
		"app:chrome":                    true,
		`app:"google chrome"`:           true,
		"proto:2":                       true,
		"method:post":                   true,
		"method:pos":                    false,
		"method:get,post":               true,
		"status:404":                    true,
		"status:4xx":                    true,
		"status:5xx,2xx":                false,
		"status:400-499":                true,
		"status:>=404":                  true,
		"status:>404":                   false,
		"status:<=404":                  true,
		"status:=404":                   true,
		"size:>20k":                     true,
		"size:>1.5mb":                   false,
		"time:>1s":                      true,
		"time:>1500":                    false,
		"time:1s-2s":                    true,
		"is:error":                      true,
		"is:changed":                    true,
		"is:marked":                     false,
		"-is:running":                   true,
		"status: size:> -":              true, // still being typed
		"status:4xx,":                   true,
		"status:abc":                    false,
		"is:nonsense":                   false,
	} {
		ok := true
		for _, term := range Parse(q) {
			ok = ok && term.holds(sum, false) != term.not
		}
		if ok != want {
			t.Errorf("%q: got %v", q, ok)
		}
	}
	if !has("Größe/ÜBER", "über") {
		t.Error("letters beyond ASCII have cases, too")
	}
}

func ids(page []Summary) string {
	out := []string{}
	for _, s := range page {
		out = append(out, fmt.Sprint(s.ID))
	}
	return strings.Join(out, " ")
}

// find waits until the content has been searched.
func find(t *testing.T, s *Store, q string) string {
	t.Helper()
	for end := time.Now().Add(5 * time.Second); time.Now().Before(end); time.Sleep(2 * time.Millisecond) {
		if p := s.Page(Filter{Terms: Parse(q)}, 0, 1000, 0); !p.Searching {
			return ids(p.Records)
		}
	}
	t.Fatalf("%q: the search does not end", q)
	return ""
}

func TestContentSearch(t *testing.T) {
	s, err := Open(t.TempDir(), DefaultLimits)
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	add := func(header, req, resp string) *Tx {
		tx := s.Begin("http", "c", "GET", "https://a.test/")
		tx.Edit(func(r *Record) { r.ReqHeader, r.RespHeader = "GET / HTTP/1.1\r\nX-Token: Secret\r\n\r\n", header })
		_, _ = tx.ReqBody().Write([]byte(req))
		_, _ = tx.RespBody().Write([]byte(resp))
		return tx
	}
	var z bytes.Buffer
	w := gzip.NewWriter(&z)
	_, _ = w.Write([]byte(strings.Repeat("x", 32<<10-3) + "Needle"))
	w.Close()
	add("HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\n\r\n", "", z.String()).End(nil)
	add("HTTP/1.1 200 OK\r\nX-Kind: needle\r\n\r\n", "a needle", "").End(nil)
	add("", "", `{"name":"\u4F60\u597d"}`).End(nil)
	add("", "", "你好").End(nil)
	add("Content-Type: image/png\r\n", "", "needle").End(nil)
	running := add("", "", "needle")

	for q, want := range map[string]string{
		"body:needle":              "1 2",
		"body:NEEDLE host:a.test":  "1 2",
		"-body:needle":             "3 4 5",
		"body:needle -header:kind": "1",
		"body:needle body:needle":  "1 2",
		"body:你好":                  "3 4",
		"header:secret":            "1 2 3 4 5",
		"header:needle":            "2",
		"body:nothing":             "",
	} {
		if got := find(t, s, q); got != want {
			t.Errorf("%q: got %q, want %q", q, got, want)
		}
	}
	running.End(nil)
	for got := ""; got != "1 2 6"; time.Sleep(time.Millisecond) {
		got = find(t, s, "body:needle")
	}
	for i := range 20 { // more texts than are remembered
		find(t, s, fmt.Sprintf("body:%d", i))
	}
	if n := len(s.searches); n != maxSearches {
		t.Errorf("%d searches are kept", n)
	}
}

// Queries that name the same texts in another order must not wait for each
// other, and Match must not leave out what is still being searched.
func TestSearchesSideBySide(t *testing.T) {
	s, err := Open(t.TempDir(), DefaultLimits)
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	const n = 300
	add := func() {
		tx := s.Begin("http", "c", "GET", "https://a.test/")
		_, _ = tx.RespBody().Write([]byte("foo bar"))
		tx.End(nil)
	}
	for range n {
		add()
	}
	ctx, cancel := context.WithTimeout(t.Context(), 20*time.Second)
	defer cancel()
	if ids, err := s.Match(ctx, Filter{Terms: Parse("body:foo")}); err != nil || len(ids) != n {
		t.Fatalf("%d of %d, %v", len(ids), n, err)
	}
	done := make(chan struct{})
	go func() {
		defer close(done)
		var wg sync.WaitGroup
		for i := range 8 {
			q := []string{"body:foo body:bar", "body:bar body:foo"}[i%2]
			wg.Go(func() {
				for range 200 {
					s.List(Filter{Terms: Parse(q)}, 0, 1)
				}
			})
		}
		for range 200 {
			add()
		}
		wg.Wait()
	}()
	select {
	case <-done:
	case <-ctx.Done():
		t.Fatal("stuck")
	}
}

func TestSort(t *testing.T) {
	s, err := Open(t.TempDir(), DefaultLimits)
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	for _, n := range []int{300, 100, 300, 200} {
		tx := s.Begin("http", "c", "GET", fmt.Sprintf("https://a.test/%d", n))
		tx.Edit(func(r *Record) { r.Status = n })
		_, _ = tx.RespBody().Write(make([]byte, 1000-n))
		tx.End(nil)
	}
	for sort, want := range map[string]string{
		"": "1 2 3 4", "status": "2 4 1 3", "-status": "1 3 4 2", "size": "1 3 4 2", "url": "2 4 1 3", "-id": "4 3 2 1", "nonsense": "1 2 3 4",
	} {
		page, total := s.List(Filter{Sort: sort}, 0, 10)
		if got := ids(page); got != want || total != 4 {
			t.Errorf("%q: got %q", sort, got)
		}
	}
	for id, want := range map[int64]int{3: 3, 2: 0, 9: -1, 0: -1} {
		if p := s.Page(Filter{Sort: "status"}, 1, 1, id); p.Index != want {
			t.Errorf("record %d is at %d, want %d", id, p.Index, want)
		}
	}
	if p := s.Page(Filter{Terms: Parse("/300")}, 0, 1, 3); p.Index != 1 {
		t.Errorf("found at %d", p.Index)
	}
	if page, total := s.List(Filter{Sort: "status"}, 1, 2); ids(page) != "4 1" || total != 4 {
		t.Errorf("second page: %v", ids(page))
	}
	if page, _ := s.List(Filter{Sort: "status"}, 9, 2); len(page) != 0 {
		t.Errorf("behind the end: %v", ids(page))
	}
}

func TestPauseAndMarks(t *testing.T) {
	s, err := Open(t.TempDir(), DefaultLimits)
	if err != nil {
		t.Fatal(err)
	}
	before := s.Begin("http", "c", "GET", "https://a.test/1")
	s.Pause(true)
	lost := s.Begin("http", "c", "GET", "https://a.test/lost")
	lost.Edit(func(r *Record) { t.Error("an unrecorded request was changed") })
	_, _ = lost.RespBody().Write([]byte("x"))
	lost.AddFrame(Frame{})
	lost.End(nil)
	_, _ = before.RespBody().Write([]byte("kept"))
	before.End(nil)
	s.Record("http", "c", "GET", "https://a.test/2").End(nil)
	s.Pause(false)
	s.Begin("http", "c", "GET", "https://a.test/3").End(nil)

	if err := s.SetMarks([]int64{1, 3, 99}, true); err != nil {
		t.Fatal(err)
	}
	if err := s.SetMarks([]int64{3}, false); err != nil {
		t.Fatal(err)
	}
	check := func(s *Store) {
		t.Helper()
		page, _ := s.List(Filter{}, 0, 10)
		if ids(page) != "1 2 3" || !page[0].Marked || page[1].Marked || page[0].RespSize != 4 {
			t.Errorf("%+v", page)
		}
		// Clearing the list hides everything but what is marked.
		if page, _ := s.List(Filter{After: 3, Marked: true}, 0, 10); ids(page) != "1" {
			t.Errorf("marked: %v", ids(page))
		}
		if page, _ := s.List(Filter{Terms: Parse("is:marked")}, 0, 10); ids(page) != "1" {
			t.Errorf("is:marked: %v", ids(page))
		}
		if g := s.Groups(Filter{After: 2}); g.Total != 1 || g.Marked != 1 {
			t.Errorf("%+v", g)
		}
		if g := s.Groups(Filter{After: 2, Marked: true}); g.Total != 1 || g.Hosts[0].Count != 1 {
			t.Errorf("%+v", g)
		}
	}
	check(s)
	if err := s.Close(); err != nil {
		t.Fatal(err)
	}
	if s, err = Reopen(s.Dir, DefaultLimits); err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	check(s)
}

func BenchmarkFilter(b *testing.B) {
	s, err := Open(b.TempDir(), DefaultLimits)
	if err != nil {
		b.Fatal(err)
	}
	defer s.Close()
	for i := range 100_000 {
		s.Begin("http", "c", "GET", fmt.Sprintf("https://host%d.example.com/v1/some/longer/path/%d?with=parameters", i%50, i)).End(nil)
	}
	s.ending.Wait()
	for _, q := range []string{"", "nothing", "host:host7 status:>=400", "-host:host7"} {
		b.Run("q="+q, func(b *testing.B) {
			for b.Loop() {
				s.List(Filter{Terms: Parse(q)}, 0, 100)
			}
		})
	}
	b.Run("sort", func(b *testing.B) {
		for b.Loop() {
			s.List(Filter{Sort: "-time"}, 0, 100)
		}
	})
	b.Run("groups", func(b *testing.B) {
		for b.Loop() {
			s.Groups(Filter{})
		}
	})
}
