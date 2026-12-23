package capture

import (
	"bytes"
	"compress/gzip"
	"context"
	"fmt"
	"reflect"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"
)

// where reads conditions as "field op value; …", with "!" in front of the
// field for the opposite and "^" for a difference between capital and small
// letters.
func where(t testing.TB, q string) []Term {
	t.Helper()
	var list []Condition
	for one := range strings.SplitSeq(q, "; ") {
		if one == "" {
			continue
		}
		var c Condition
		one, c.Not = strings.CutPrefix(one, "!")
		one, c.Case = strings.CutPrefix(one, "^")
		parts := strings.SplitN(one, " ", 3)
		c.Field, c.Op, c.Value = parts[0], parts[1], parts[2]
		list = append(list, c)
	}
	terms, err := Compile(list)
	if err != nil {
		t.Fatal(err)
	}
	return terms
}

func TestConditions(t *testing.T) {
	sum := &Summary{ID: 1, Method: "POST", URL: "https://API.example.com:8443/v1/Users?q=a,b&t=x:y", Proto: "HTTP/2.0", Status: 404,
		Type: "application/json", RespSize: 20480, Duration: 1_500_000, Done: true, App: "Google Chrome", Changed: true}
	for q, want := range map[string]bool{
		"":                                true,
		"summary contains users":          true,
		"summary contains post https://a": true,
		"summary contains 404":            true,
		"summary contains nope":           false,
		"!summary contains nope":          true,
		"summary is post":                 true,
		"summary contains users; summary contains nope": false,
		"summary contains ":                             true, // not filled in yet
		"status is ":                                    true,
		"url contains HTTPS":                            true,
		"^url contains api":                             false,
		"^url contains API":                             true,
		"host is api.example.com:8443":                  true,
		"^host is api.example.com:8443":                 false,
		"!host is api.example.com:8443":                 false,
		"host is example.com":                           false,
		"host starts api.":                              true,
		"host ends :8443":                               true,
		"host starts example":                           false,
		"host like *.example.com:*":                     true,
		"host like example.com*":                        false,
		"path like /v?/users*":                          true,
		"^path like /v?/users*":                         false,
		"path contains example":                         false,
		`path matches ^/v\d+/(users|x)`:                 true,
		`^path matches ^/v\d+/users`:                    false,
		`!path matches ^/v\d+/users`:                    false,
		"type contains json":                            true,
		"app is google chrome":                          true,
		"proto contains 2":                              true,
		"method is pos":                                 false,
		"status is 404":                                 true,
		"status is 4XX":                                 true,
		"!status is 4xx":                                false,
		"status is 5xx":                                 false,
		"status ge 4xx":                                 true,
		"status gt 4xx":                                 false,
		"status le 4xx":                                 true,
		"status lt 4xx":                                 false,
		"status ge 404":                                 true,
		"status gt 404":                                 false,
		"size gt 20k":                                   true,
		"size gt 1.5MB":                                 false,
		"time gt 1s":                                    true,
		"time gt 1500":                                  false,
		"time ge 1s; time lt 2s":                        true,
		"state is error":                                true,
		"state is changed":                              true,
		"state is marked":                               false,
		"!state is running":                             true,
	} {
		ok := true
		for _, term := range where(t, q) {
			ok = ok && term.holds(sum, false) != term.not
		}
		if ok != want {
			t.Errorf("%q: got %v", q, ok)
		}
	}
	for _, c := range []Condition{
		{Field: "url", Op: "matches", Value: "("}, {Field: "req_body", Op: "matches", Value: "["}, {Field: "url", Op: "gt", Value: "1"},
		{Field: "size", Op: "contains", Value: "1"}, {Field: "size", Op: "is", Value: "big"}, {Field: "status", Op: "like", Value: "4xx"},
		{Field: "state", Op: "is", Value: "x"}, {Field: "x", Op: "is", Value: "x"}, {Field: "resp_body", Op: "x", Value: "x"},
	} {
		if _, err := Compile([]Condition{c}); err == nil {
			t.Errorf("%+v was accepted", c)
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
		if p := s.Page(Filter{Terms: where(t, q)}, 0, 1000, 0); !p.Searching {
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
		"resp_body contains needle":               "1",
		"req_body contains needle":                "2",
		"content contains needle":                 "1 2",
		"content contains NEEDLE; host is a.test": "1 2",
		"!content contains needle":                "3 4 5",
		"^resp_body contains needle":              "",
		"^resp_body contains Needle":              "1",
		"resp_body contains 你好":                   "3 4",
		"req_header contains secret":              "1 2 3 4 5",
		"resp_header contains secret":             "",
		"resp_header is x-kind: needle":           "2",
		"resp_header starts X-Kind":               "2",
		"!resp_header like x-kind*":               "1 3 4 5",
		"req_body is a needle":                    "2",
		"req_body is needle":                      "",
		"resp_body ends needle":                   "1",
		"resp_body starts xxx":                    "1",
		"resp_body like x*needle":                 "1",
		"resp_body matches x{9}need":              "1",
		"^resp_body matches need":                 "",
		"content contains nothing":                "",
	} {
		if got := find(t, s, q); got != want {
			t.Errorf("%q: got %q, want %q", q, got, want)
		}
	}
	running.End(nil)
	for got := ""; got != "1 2 6"; time.Sleep(time.Millisecond) {
		got = find(t, s, "content contains needle")
	}
	for i := range 20 { // more texts than are remembered
		find(t, s, fmt.Sprintf("content contains %d", i))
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
	if ids, err := s.Match(ctx, Filter{Terms: where(t, "content contains foo")}); err != nil || len(ids) != n {
		t.Fatalf("%d of %d, %v", len(ids), n, err)
	}
	done := make(chan struct{})
	go func() {
		defer close(done)
		var wg sync.WaitGroup
		for i := range 8 {
			q := []string{"content contains foo; content contains bar", "content contains bar; content contains foo"}[i%2]
			terms := where(t, q)
			wg.Go(func() {
				for range 200 {
					s.List(Filter{Terms: terms}, 0, 1)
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
	if p := s.Page(Filter{Terms: where(t, "url contains /300")}, 0, 1, 3); p.Index != 1 {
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
		if page, _ := s.List(Filter{Terms: where(t, "state is marked")}, 0, 10); ids(page) != "1" {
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

// The counts by program and host are what a click on them would show, whatever
// is chosen now.
func TestGroups(t *testing.T) {
	s, err := Open(t.TempDir(), DefaultLimits)
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	for _, r := range [][3]string{
		{"b", "https://x.test/1", "12"}, {"b", "https://y.test/2", "345"}, {"A", "https://x.test/3", "6789"}, {"", "https://x.test/4", "0"},
	} {
		tx := s.Begin("http", "c", "GET", r[1])
		tx.Edit(func(rec *Record) { rec.App = r[0] })
		_, _ = tx.RespBody().Write([]byte(r[2]))
		tx.End(nil)
	}
	x, y := HostCount{Host: "x.test", Count: 1}, HostCount{Host: "y.test", Count: 1}
	for _, c := range []struct {
		f     Filter
		bytes int64
	}{{Filter{}, 10}, {Filter{App: "b"}, 5}, {Filter{App: "b", Host: "y.test"}, 3}, {Filter{Host: "x.test"}, 7}} {
		g := s.Groups(c.f)
		if want := []AppCount{{"A", "", 1, []HostCount{x}}, {"b", "", 2, []HostCount{x, y}}}; !reflect.DeepEqual(g.Apps, want) {
			t.Errorf("%+v: %+v", c.f, g.Apps)
		}
		if want := []HostCount{{"x.test", 3, true, true}, {"y.test", 1, false, true}}; !slices.Equal(g.Hosts, want) || g.Total != 4 || g.Bytes != c.bytes {
			t.Errorf("%+v: %+v", c.f, g)
		}
	}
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
	for _, q := range []string{"", "summary contains nothing", "host contains host7; status ge 400", "!host matches host7"} {
		b.Run("q="+q, func(b *testing.B) {
			terms := where(b, q)
			for b.Loop() {
				s.List(Filter{Terms: terms}, 0, 100)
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

func TestKinds(t *testing.T) {
	s, err := Open(t.TempDir(), DefaultLimits)
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	for _, r := range []struct {
		kind, url, proto, typ string
		status                int
	}{
		{"http", "http://a.test/", "HTTP/1.1", "text/html; charset=utf-8", 200},
		{"http", "https://a.test/", "HTTP/2.0", "application/problem+json", 404},
		{"http", "https://a.test/", "HTTP/2.0", "image/svg+xml", 200},
		{"http", "https://a.test/", "HTTP/1.1", "text/event-stream", 200},
		{"websocket", "https://a.test/", "HTTP/1.1", "", 101},
		{"http", "https://a.test/", "HTTP/2.0", "text/javascript", 304},
		{"http", "https://a.test/", "HTTP/2.0", "application/zip", 500},
		{"http", "https://a.test/", "HTTP/2.0", "", 0}, // failed
	} {
		tx := s.Begin(r.kind, "c", "GET", r.url)
		tx.Edit(func(rec *Record) {
			rec.Status, rec.Proto, rec.RespHeader = r.status, r.proto, "Content-Type: "+r.typ+"\r\n"
			if r.status == 0 {
				rec.Error = "refused"
			}
		})
		tx.End(nil)
	}
	for only, want := range map[string]string{
		"": "1 2 3 4 5 6 7 8", "http": "1", "ws": "5", "sse": "4", "ws,sse": "4 5", "h1": "1 4 5",
		"json": "2", "html": "1", "xml": "", "image": "3", "js": "6", "binary": "7", "text": "",
		"1xx": "5", "3xx,5xx": "6 7", "error": "2 7 8", "json,js,4xx": "2", "h2,2xx": "3", "nonsense": "", "json,nonsense": "",
	} {
		page, _ := s.List(Filter{Only: only}, 0, 10)
		if got := ids(page); got != want {
			t.Errorf("%q: got %q, want %q", only, got, want)
		}
	}
}

// A finished record reaches the index even if the last thing in the queue is a
// piece of another one, which may go on for long.
func TestFinishedBeforeAnotherBody(t *testing.T) {
	s, err := Open(t.TempDir(), DefaultLimits)
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	long := s.Begin("http", "c", "GET", "https://a.test/long")
	for i := range 300 {
		tx := s.Begin("http", "c", "GET", "https://a.test/")
		tx.End(nil)
		for range 3 {
			_, _ = long.RespBody().Write([]byte("piece"))
		}
		for end := time.Now().Add(time.Second); s.all()[i+1].state.Load().tx != nil; time.Sleep(100 * time.Microsecond) {
			if time.Now().After(end) {
				t.Fatalf("record %d stays in memory", i+2)
			}
		}
	}
	long.End(nil)
}
