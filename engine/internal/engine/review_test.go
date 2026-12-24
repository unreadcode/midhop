package engine

import (
	"context"
	"crypto/tls"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"
	"time"

	"midhop/internal/capture"
	"midhop/internal/rules"
)

// Servers close connections on which nothing is asked for some time.
func TestHeldLongerThanTheServerWaits(t *testing.T) {
	l := newLab(t, http.HandlerFunc(echo), false, true, capture.DefaultLimits, func(s *http.Server) { s.ReadHeaderTimeout = 200 * time.Millisecond })
	setRules(t, l, rules.Rule{Kind: rules.Slow, URL: "*", Delay: 600})
	for _, method := range []string{"GET", "POST"} {
		c := l.client(false) // a new connection each time
		resp, _ := send(t, c, method, "/a", strings.NewReader(map[string]string{"POST": "x"}[method]))
		if resp.StatusCode != 200 {
			t.Errorf("%s: %d", method, resp.StatusCode)
		}
	}
}

func TestConnectionFieldsStayOnTheirConnection(t *testing.T) {
	plain := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		h := w.Header()
		h.Set("Keep-Alive", "timeout=5")
		h.Set("Upgrade", "h2c")
		h.Set("Connection", "X-Hop")
		h.Set("X-Hop", "1")
		h.Set("X-End", "1")
	}))
	defer plain.Close()
	l := newLab(t, http.HandlerFunc(echo), true, true, capture.DefaultLimits)
	setRules(t, l, rules.Rule{Kind: rules.MapRemote, URL: "*", To: plain.URL})
	resp, _ := send(t, l.client(true), "GET", "/a", nil)
	for _, name := range []string{"Keep-Alive", "Upgrade", "Connection", "X-Hop"} {
		if resp.Header.Get(name) != "" {
			t.Errorf("%s was passed on", name)
		}
	}
	if resp.Header.Get("X-End") == "" {
		t.Error("X-End is missing")
	}
}

func TestBodyForResponseThatHadNone(t *testing.T) {
	both(t, func(t *testing.T, l *lab, c *http.Client) {
		setRules(t, l, rules.Rule{Kind: rules.Pause, URL: "*", Op: "response"})
		defer l.e.Attend()()
		text := "hello"
		for range 2 { // the connection must still be in step
			go func() {
				for end := time.Now().Add(5 * time.Second); time.Now().Before(end); time.Sleep(2 * time.Millisecond) {
					if list, _ := l.e.Held(); len(list) == 1 {
						_ = l.e.Release(list[0].ID, Release{Edit: true, Status: 200, Header: "X: y\n", Body: &text})
						return
					}
				}
			}()
			if resp, got := send(t, c, "GET", "/none", nil); resp.StatusCode != 200 || got != text {
				t.Errorf("%d %q", resp.StatusCode, got)
			}
		}
	})
}

func TestNothingIsReadAheadWithoutUser(t *testing.T) {
	more := make(chan struct{})
	l := newLab(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = io.WriteString(w, "first\n")
		_ = http.NewResponseController(w).Flush()
		<-more
	}), false, true, capture.DefaultLimits)
	defer close(more)
	setRules(t, l, rules.Rule{Kind: rules.Pause, URL: "*", Op: "both"})
	ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
	defer cancel()
	req, _ := http.NewRequestWithContext(ctx, "GET", "https://example.com/", nil)
	resp, err := l.client(false).Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	if _, err := io.ReadFull(resp.Body, make([]byte, 6)); err != nil {
		t.Error(err)
	}
}

func TestClientLeavesWhileResponseIsHeld(t *testing.T) {
	both(t, func(t *testing.T, l *lab, c *http.Client) {
		setRules(t, l, rules.Rule{Kind: rules.Pause, URL: "*", Op: "response"})
		defer l.e.Attend()()
		ctx, cancel := context.WithCancel(t.Context())
		done := make(chan struct{})
		go func() {
			defer close(done)
			req, _ := http.NewRequestWithContext(ctx, "POST", "https://example.com/a", strings.NewReader("x"))
			if resp, err := c.Do(req); err == nil {
				resp.Body.Close()
			}
		}()
		waitHeld(t, l.e)
		cancel()
		<-done
		waitNothingHeld(t, l.e)
	})
}

// The tunnel leads to one server, the name in the request belongs to another.
func TestEditedPathStaysInTheTunnel(t *testing.T) {
	both(t, func(t *testing.T, l *lab, c *http.Client) {
		setRules(t, l, rules.Rule{Kind: rules.Pause, URL: "*", Op: "request"})
		defer l.e.Attend()()
		c.Transport.(*http.Transport).Proxy = func(*http.Request) (*url.URL, error) { return url.Parse("http://" + l.e.Addr()) }
		c.Transport.(*http.Transport).TLSClientConfig = &tls.Config{RootCAs: l.pool}
		got := make(chan string, 1)
		go func() {
			req, _ := http.NewRequest("GET", "https://example.com/a", nil)
			req.Host = "other.test"
			resp, err := c.Do(req)
			if err != nil {
				got <- err.Error()
				return
			}
			resp.Body.Close()
			got <- resp.Status + " " + resp.Header.Get("X-Got")
		}()
		h := waitHeld(t, l.e)
		if err := l.e.Release(h.ID, Release{Edit: true, Method: "GET", URL: "https://other.test/b", Header: h.Header}); err != nil {
			t.Fatal(err)
		}
		if s := <-got; !strings.HasPrefix(s, "200 OK GET /b host=other.test") {
			t.Error(s)
		}
	})
}
