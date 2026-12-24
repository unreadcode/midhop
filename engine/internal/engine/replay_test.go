package engine

import (
	"fmt"
	"io"
	"net/http"
	"strings"
	"testing"
	"time"

	"midhop/internal/capture"
)

func TestReplay(t *testing.T) {
	release := make(chan struct{})
	l := newLab(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/slow" {
			w.WriteHeader(200)
			_ = http.NewResponseController(w).Flush()
			<-release
			return
		}
		b, _ := io.ReadAll(r.Body)
		if r.URL.Path == "/x" {
			w.Header().Set("Location", "/elsewhere") // not followed
		}
		w.WriteHeader(302)
		fmt.Fprintf(w, "%s %s %s %q %q %s", r.Proto, r.Method, r.Host, r.Header["User-Agent"], r.Header["X-A"], b)
	}), true, true, capture.DefaultLimits)
	defer close(release)
	resp, err := l.client(true).Post("https://example.com/first", "text/plain", strings.NewReader("\xffbinary"))
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	answer := func(r Replay) string {
		t.Helper()
		id, err := l.e.Replay(t.Context(), r)
		if err != nil {
			t.Fatal(err)
		}
		for range 500 {
			if rec, done, _ := l.e.Store.Get(id); done && rec.Resp.Stored == rec.Resp.Size {
				f := rec.Resp.Open(l.e.Store.Dir)
				defer f.Close()
				b, _ := io.ReadAll(f)
				return string(b)
			}
			time.Sleep(10 * time.Millisecond)
		}
		t.Fatal("no answer")
		return ""
	}
	for range 100 { // until the first request has reached the disk
		if rec, done, _ := l.e.Store.Get(1); done && rec.Req.Stored == rec.Req.Size {
			break
		}
		time.Sleep(10 * time.Millisecond)
	}
	got := answer(Replay{Method: "PUT", URL: "https://example.com/x", BodyFrom: 1,
		Header: ":method: POST\r\nX-A: 1\nx-a: 2\nHost: other.test\nContent-Length: 99\nConnection: close\n"})
	if want := "HTTP/2.0 PUT other.test [] [\"1\" \"2\"] \xffbinary"; got != want {
		t.Errorf("got %q, want %q", got, want)
	}
	if got := answer(Replay{Method: "GET", URL: "https://example.com/x", HTTP1: true, Header: "User-Agent: me"}); got != `HTTP/1.1 GET example.com ["me"] [] ` {
		t.Errorf("%q", got)
	}
	// The ID comes back while the answer is still running.
	id, err := l.e.Replay(t.Context(), Replay{Method: "GET", URL: "https://example.com/slow"})
	if err != nil {
		t.Fatal(err)
	}
	if rec, done, _ := l.e.Store.Get(id); done || !strings.HasSuffix(rec.URL, "/slow") {
		t.Errorf("%+v", rec)
	}
	// A failure is a record as well.
	id, err = l.e.Replay(t.Context(), Replay{Method: "GET", URL: "https://127.0.0.1:1/"})
	if rec, _, _ := l.e.Store.Get(id); err != nil || rec.Status != 502 {
		t.Errorf("%v %+v", err, rec)
	}
	for _, bad := range []Replay{{Method: "GET", URL: "ftp://a"}, {Method: "GET", URL: "example.com"}, {Method: "G T", URL: "http://a"},
		{Method: "GET", URL: "http://a.test", Header: "nonsense"}, {Method: "GET", URL: "http://a.test", BodyFrom: 99}} {
		if _, err := l.e.Replay(t.Context(), bad); err == nil {
			t.Errorf("accepted %+v", bad)
		}
	}
}

func TestReplayToUndecryptedHost(t *testing.T) {
	l := newLab(t, http.NotFoundHandler(), true, true, capture.DefaultLimits)
	l.e.SetPassthrough([]string{"example.com"})
	if _, err := l.e.Replay(t.Context(), Replay{Method: "GET", URL: "https://example.com/"}); err == nil || l.e.Store.Count() != 0 {
		t.Error("claims to have sent a request that cannot be read", err)
	}
}

// An imported body has lost its encoding, so it must not be announced.
func TestReplayImported(t *testing.T) {
	s, err := capture.Open(t.TempDir(), capture.DefaultLimits)
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	id, err := s.Import(t.Context(), capture.Record{Kind: "http"}, []byte("text"), nil)
	if err != nil {
		t.Fatal(err)
	}
	for end := time.Now().Add(5 * time.Second); time.Now().Before(end); time.Sleep(time.Millisecond) {
		if r, done, _ := s.Get(id); done && r.Req.Stored == 4 {
			break
		}
	}
	req, err := Replay{Method: "POST", URL: "https://a.test/", BodyFrom: id, Header: "Content-Encoding: gzip\nX-A: 1\n"}.request(t.Context(), s)
	if err != nil || req.Header.Get("Content-Encoding") != "" || req.Header.Get("X-A") != "1" || req.ContentLength != 4 {
		t.Errorf("%v %+v", err, req)
	}
}
