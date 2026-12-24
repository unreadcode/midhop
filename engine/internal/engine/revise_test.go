package engine

import (
	"bytes"
	"compress/gzip"
	"context"
	"fmt"
	"io"
	"net/http"
	"strings"
	"testing"
	"time"

	"midhop/internal/capture"
	"midhop/internal/rules"
)

func zip(s string) []byte {
	var b bytes.Buffer
	z := gzip.NewWriter(&b)
	_, _ = z.Write([]byte(s))
	z.Close()
	return b.Bytes()
}

// echo answers with what it got, or in the way the path says.
func echo(w http.ResponseWriter, r *http.Request) {
	b, _ := io.ReadAll(r.Body)
	switch r.URL.Path {
	case "/gzip":
		if !strings.Contains(r.Header.Get("Accept-Encoding"), "gzip") {
			fmt.Fprint(w, "no gzip wanted: old")
			return
		}
		w.Header().Set("Content-Encoding", "gzip")
		_, _ = w.Write(zip(strings.Repeat("old text ", 100)))
	case "/br":
		w.Header().Set("Content-Encoding", "br")
		fmt.Fprint(w, "old")
	case "/large":
		for range 9 {
			_, _ = w.Write(bytes.Repeat([]byte("old "), 1<<18))
			_ = http.NewResponseController(w).Flush()
		}
	case "/events":
		sse(w, r)
	case "/trailer":
		w.Header().Set("Trailer", "X-Sum")
		fmt.Fprint(w, "nothing here")
		w.Header().Set("X-Sum", "7")
	case "/none":
		w.WriteHeader(204)
	default:
		w.Header().Set("X-Got", fmt.Sprintf("%s %s host=%s len=%d enc=%s a=%s", r.Method, r.URL.RequestURI(), r.Host, r.ContentLength, r.Header.Get("Content-Encoding"), r.Header.Get("X-A")))
		w.Header().Set("Etag", "e")
		_, _ = w.Write(b)
	}
}

func both(t *testing.T, f func(t *testing.T, l *lab, c *http.Client)) {
	for _, h2 := range []bool{false, true} {
		t.Run(fmt.Sprintf("h2=%v", h2), func(t *testing.T) {
			l := newLab(t, http.HandlerFunc(echo), h2, true, capture.DefaultLimits)
			c := l.client(h2)
			c.Transport.(*http.Transport).DisableCompression = true
			f(t, l, c)
		})
	}
}

func send(t *testing.T, c *http.Client, method, path string, body io.Reader, header ...string) (*http.Response, string) {
	t.Helper()
	req, _ := http.NewRequest(method, "https://example.com"+path, body)
	for i := 0; i < len(header); i += 2 {
		req.Header.Set(header[i], header[i+1])
	}
	resp, err := c.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	b, err := io.ReadAll(resp.Body)
	if err != nil {
		t.Fatal(err)
	}
	return resp, string(b)
}

func TestRewriteBodies(t *testing.T) {
	both(t, func(t *testing.T, l *lab, c *http.Client) {
		setRules(t, l,
			rules.Rule{Name: "in", Kind: rules.Body, URL: "example.com/*", Find: "secret", Value: "public!"},
			rules.Rule{Name: "out", Kind: rules.Body, URL: "example.com/*", Response: true, Find: `o(l)d`, Regexp: true, Value: "new$1"},
			rules.Rule{Name: "all", Kind: rules.Body, URL: "example.com/whole", Response: true, Value: "{}"})

		resp, body := send(t, c, "POST", "/a", strings.NewReader("a secret, old"))
		if body != "a public!, newl" || !strings.Contains(resp.Header.Get("X-Got"), "len=14") || resp.ContentLength != 15 {
			t.Errorf("%q %v", body, resp.Header)
		}
		// Without a length, so in chunks.
		resp, body = send(t, c, "POST", "/a", io.MultiReader(strings.NewReader("a secret")))
		if body != "a public!" || !strings.Contains(resp.Header.Get("X-Got"), "len=9") {
			t.Errorf("%q %v", body, resp.Header)
		}
		resp, body = send(t, c, "POST", "/a", bytes.NewReader(zip("a secret")), "Content-Encoding", "gzip")
		if body != "a public!" || !strings.Contains(resp.Header.Get("X-Got"), "enc= ") {
			t.Errorf("%q %v", body, resp.Header)
		}
		// Not changed, so it stays as it was.
		resp, body = send(t, c, "POST", "/a", bytes.NewReader(zip("nothing")), "Content-Encoding", "gzip")
		if body != string(zip("nothing")) || !strings.Contains(resp.Header.Get("X-Got"), "enc=gzip") {
			t.Errorf("%q %v", body, resp.Header)
		}
		if resp, body = send(t, c, "GET", "/gzip", nil, "Accept-Encoding", "br, gzip"); body != strings.Repeat("newl text ", 100) || resp.Header.Get("Content-Encoding") != "" {
			t.Errorf("%.40q %v", body, resp.Header)
		}
		if _, body = send(t, c, "GET", "/gzip", nil, "Accept-Encoding", "br"); body != "no gzip wanted: newl" {
			t.Errorf("%q", body)
		}
		if resp, body = send(t, c, "GET", "/br", nil); body != "old" || resp.Header.Get("Content-Encoding") != "br" {
			t.Errorf("%q", body)
		}
		if _, body = send(t, c, "GET", "/large", nil); len(body) != 9<<20 || strings.Contains(body, "new") {
			t.Errorf("%d bytes", len(body))
		}
		if resp, body = send(t, c, "GET", "/trailer", nil); body != "nothing here" || resp.Trailer.Get("X-Sum") != "7" {
			t.Errorf("%q %v", body, resp.Trailer)
		}
		if resp, body = send(t, c, "GET", "/none", nil); body != "" || resp.StatusCode != 204 {
			t.Errorf("%q %d", body, resp.StatusCode)
		}
		if resp, body = send(t, c, "HEAD", "/whole", nil); body != "" || resp.StatusCode != 200 {
			t.Errorf("%q %d", body, resp.StatusCode)
		}
		if _, body = send(t, c, "POST", "/whole", strings.NewReader("x")); body != "{}" {
			t.Errorf("%q", body)
		}
		if _, body = send(t, c, "GET", "/events", nil); strings.Count(body, "data:") == 0 {
			t.Errorf("%q", body)
		}
		recs := l.records(t)
		if r := recs[0]; body == "" || len(r.Rules) != 2 || r.Rules[0] != "in" || r.Rules[1] != "out" {
			t.Errorf("%v", r.Rules)
		}
		if r := recs[3]; len(r.Rules) != 0 {
			t.Errorf("a rule that changed nothing is named: %v", r.Rules)
		}
		for i, want := range map[int]string{6: "compressed with br", 7: "larger than 8 MB", 12: "a stream"} {
			if !strings.Contains(recs[i].Note, want) {
				t.Errorf("%d %s: note %q", i, recs[i].URL, recs[i].Note)
			}
		}
	})
}

// waitHeld waits for one held message.
func waitHeld(t *testing.T, e *Engine) Held {
	t.Helper()
	for end := time.Now().Add(5 * time.Second); time.Now().Before(end); time.Sleep(2 * time.Millisecond) {
		if l, _ := e.Held(); len(l) == 1 {
			return l[0]
		}
	}
	t.Fatal("nothing is held")
	return Held{}
}

func waitNothingHeld(t *testing.T, e *Engine) {
	t.Helper()
	for end := time.Now().Add(5 * time.Second); time.Now().Before(end); time.Sleep(2 * time.Millisecond) {
		if l, _ := e.Held(); len(l) == 0 {
			return
		}
	}
	t.Fatal("still held")
}

func TestBreakpoints(t *testing.T) {
	both(t, func(t *testing.T, l *lab, c *http.Client) {
		setRules(t, l, rules.Rule{Name: "stop", Kind: rules.Pause, URL: "example.com/*", Op: "both"})
		// Nobody is there to release it.
		if _, body := send(t, c, "POST", "/a", strings.NewReader("free")); body != "free" {
			t.Fatalf("%q", body)
		}
		leave := l.e.Attend()
		type result struct {
			resp *http.Response
			body string
			err  error
		}
		start := func(ctx context.Context, method, path, body string) chan result {
			out := make(chan result, 1)
			go func() {
				req, _ := http.NewRequestWithContext(ctx, method, "https://example.com"+path, strings.NewReader(body))
				req.Header.Set("X-A", "1")
				resp, err := c.Do(req)
				if err != nil {
					out <- result{err: err}
					return
				}
				defer resp.Body.Close()
				b, err := io.ReadAll(resp.Body)
				out <- result{resp, string(b), err}
			}()
			return out
		}
		release := func(id int64, r Release) {
			t.Helper()
			if err := l.e.Release(id, r); err != nil {
				t.Fatal(err)
			}
		}
		text := func(s string) *string { return &s }

		// Both stages, changed.
		got := start(t.Context(), "POST", "/a", "one")
		h := waitHeld(t, l.e)
		b, err := l.e.HeldBody(h.ID)
		if h.Response || h.Method != "POST" || h.URL != "https://example.com/a" || string(b) != "one" || err != nil || strings.Contains(h.Header, "Content-Length") {
			t.Fatalf("%+v %q %v", h, b, err)
		}
		if rec, done, err := l.e.Store.Get(h.Record); err != nil || done || rec.Held != "request" {
			t.Errorf("%+v %v", rec, err)
		}
		for _, bad := range []Release{
			{Edit: true, Method: "P T", URL: h.URL}, {Edit: true, Method: "HEAD", URL: h.URL}, {Edit: true, Method: "PUT", URL: "ftp://x"},
			{Edit: true, Method: "PUT", URL: h.URL, Header: "no colon"}, {Edit: true, Method: "PUT", URL: h.URL, Header: "A: b\x00"},
		} {
			if l.e.Release(h.ID, bad) == nil {
				t.Errorf("accepted %+v", bad)
			}
		}
		release(h.ID, Release{Edit: true, Method: "put", URL: "https://example.com/b?x=1", Header: strings.Replace(h.Header, "X-A: 1", "X-A: 2", 1) + "Content-Length: 99\n", Body: text("changed")})
		for h = waitHeld(t, l.e); !h.Response; h = waitHeld(t, l.e) {
		}
		if want := "PUT /b?x=1 host=example.com len=7 enc= a=2"; h.Status != 200 || !strings.Contains(h.Header, want) {
			t.Errorf("%+v", h)
		}
		release(h.ID, Release{Edit: true, Status: 418, Header: "X-New: yes\n", Body: text("tea")})
		if r := <-got; r.err != nil || r.resp.StatusCode != 418 || r.resp.Header.Get("X-New") != "yes" || r.resp.Header.Get("Etag") != "" || r.body != "tea" {
			t.Errorf("%+v", r)
		}
		if l.e.Release(h.ID, Release{}) != ErrNotHeld {
			t.Error("released twice")
		}

		// Unchanged, then stopped.
		got = start(t.Context(), "POST", "/a", "two")
		h = waitHeld(t, l.e)
		release(h.ID, Release{})
		for h = waitHeld(t, l.e); !h.Response; h = waitHeld(t, l.e) {
		}
		release(h.ID, Release{Abort: true})
		if r := <-got; r.err == nil {
			t.Errorf("%+v", r)
		}

		// The client leaves.
		for _, method := range []string{"GET", "POST"} {
			ctx, cancel := context.WithCancel(t.Context())
			got = start(ctx, method, "/a", map[string]string{"POST": "three"}[method])
			waitHeld(t, l.e)
			cancel()
			<-got
			waitNothingHeld(t, l.e)
		}

		// The user interface goes away.
		got = start(t.Context(), "GET", "/a", "")
		waitHeld(t, l.e)
		leave()
		leave()
		if r := <-got; r.err != nil || r.resp.StatusCode != 200 {
			t.Errorf("%+v", r)
		}
		recs := l.records(t)
		if r := recs[1]; r.Method != "PUT" || r.SentTo != "https://example.com/b?x=1" || r.Status != 418 || strings.Join(r.Rules, " ") != "stop" || r.Held != "" || body(t, l, r.Req) != "changed" || body(t, l, r.Resp) != "tea" {
			t.Errorf("%+v", r)
		}
		if r := recs[2]; !strings.Contains(r.Error, "breakpoint") || len(r.Rules) != 0 {
			t.Errorf("%+v", r)
		}
	})
}

// Stopping the engine must not wait for the user.
func TestCloseWhileHeld(t *testing.T) {
	both(t, func(t *testing.T, l *lab, c *http.Client) {
		setRules(t, l, rules.Rule{Kind: rules.Pause, URL: "*", Op: "request"})
		defer l.e.Attend()()
		go func() {
			if resp, err := c.Get("https://example.com/"); err == nil {
				resp.Body.Close()
			}
		}()
		waitHeld(t, l.e)
		done := make(chan struct{})
		go func() { l.e.Close(); close(done) }()
		select {
		case <-done:
		case <-time.After(5 * time.Second):
			t.Fatal("Close hangs")
		}
	})
}
