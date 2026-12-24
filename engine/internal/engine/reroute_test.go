package engine

import (
	"bytes"
	"crypto/tls"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"slices"
	"strings"
	"testing"
	"time"

	"midhop/internal/capture"
	"midhop/internal/rules"
)

func setRules(t *testing.T, l *lab, list ...rules.Rule) {
	t.Helper()
	for i := range list {
		list[i].On = true
	}
	l.e.Rules = new(rules.Set)
	if err := l.e.Rules.Replace(list); err != nil {
		t.Fatal(err)
	}
}

// The client speaks one protocol, the other server perhaps another one.
func TestMapRemote(t *testing.T) {
	plain := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		b, _ := io.ReadAll(r.Body)
		w.Header().Set("Trailer", "X-End")
		fmt.Fprintf(w, "plain %s %s %s %s", r.Method, r.Host, r.URL.RequestURI(), b)
		w.Header().Set("X-End", "1")
	}))
	defer plain.Close()
	for _, h2 := range []bool{false, true} {
		t.Run(fmt.Sprintf("h2=%v", h2), func(t *testing.T) {
			l := newLab(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				fmt.Fprintf(w, "tls %s %s", r.Host, r.URL.RequestURI())
			}), h2, true, capture.DefaultLimits)
			l.clash.hosts.Store("local.test", plain.Listener.Addr().String())
			setRules(t, l,
				rules.Rule{Name: "api", Kind: rules.MapRemote, URL: "example.com/api/*", To: "http://local.test/v2/*"},
				rules.Rule{Name: "host", Kind: rules.Header, URL: "example.com/api/named", Op: "set", Field: "Host", Value: "named.test"},
				rules.Rule{Name: "dead", Kind: rules.MapRemote, URL: "nowhere.test/*", To: "https://example.com"},
				rules.Rule{Name: "none", Kind: rules.MapRemote, URL: "example.com/none", To: "https://nowhere.test"},
			)
			c := l.client(h2)
			do := func(url, want string) {
				t.Helper()
				resp, err := c.Post(url, "text/plain", strings.NewReader("sent"))
				if err != nil {
					t.Fatal(err)
				}
				defer resp.Body.Close()
				if b, _ := io.ReadAll(resp.Body); !strings.HasPrefix(string(b), want) {
					t.Errorf("%s: %q, want %q", url, b, want)
				}
			}
			// The connection to the first server stays usable in between.
			do("https://example.com/a", "tls example.com /a")
			do("https://example.com/api/x?y=z", "plain POST local.test /v2/x?y=z sent")
			do("https://example.com/b", "tls example.com /b")
			do("https://example.com/api/named", "plain POST named.test /v2/named sent")
			do("https://example.com/none", "")
			rec, _, err := l.e.Store.Get(2)
			if err != nil || rec.URL != "https://example.com/api/x?y=z" || rec.SentTo != "http://local.test/v2/x?y=z" ||
				rec.Status != 200 || rec.Req.Size != 4 || !strings.Contains(rec.ReqHeader, "local.test") || !strings.Contains(rec.RespTrail, "X-End") {
				t.Errorf("%+v %v", rec, err)
			}
			if rec, _, _ := l.e.Store.Get(5); rec.Status != 502 {
				t.Errorf("a server that does not exist: %+v", rec)
			}
			// The first server need not exist. Without it there is no HTTP/2.
			c = l.client(false)
			do("https://nowhere.test/q", "tls example.com /q")
			do("http://example.com/api/plain", "plain POST local.test /v2/plain sent")
		})
	}
}

func TestBlock(t *testing.T) {
	for _, h2 := range []bool{false, true} {
		t.Run(fmt.Sprintf("h2=%v", h2), func(t *testing.T) {
			asked := 0
			l := newLab(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { asked++ }), h2, true, capture.DefaultLimits)
			setRules(t, l,
				rules.Rule{Kind: rules.Block, URL: "example.com/no", Status: 403},
				rules.Rule{Kind: rules.Block, URL: "example.com/cut"},
				rules.Rule{Kind: rules.Block, URL: "nowhere.test/*", Status: 503},
			)
			c := l.client(h2)
			resp, err := c.Post("https://example.com/no", "text/plain", bytes.NewReader(make([]byte, 1<<20)))
			if err != nil {
				t.Fatal(err)
			}
			b, _ := io.ReadAll(resp.Body)
			resp.Body.Close()
			if resp.StatusCode != 403 || !strings.Contains(string(b), "blocked") {
				t.Errorf("%d %q", resp.StatusCode, b)
			}
			if resp, err := c.Get("https://example.com/cut"); err == nil {
				t.Errorf("answered %d", resp.StatusCode)
			}
			if resp, err := l.client(false).Get("https://nowhere.test/"); err != nil || resp.StatusCode != 503 {
				t.Error(resp, err)
			}
			if asked != 0 {
				t.Error("the server was asked")
			}
			rec, _, err := l.e.Store.Get(1)
			if err != nil || rec.Status != 403 || rec.Error == "" || rec.Req.Size != 1<<20 || rec.Resp.Size != int64(len(b)) {
				t.Errorf("%+v %v", rec, err)
			}
		})
	}
}

func TestSlow(t *testing.T) {
	for _, h2 := range []bool{false, true} {
		t.Run(fmt.Sprintf("h2=%v", h2), func(t *testing.T) {
			l := newLab(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { _, _ = w.Write(make([]byte, 50_000)) }), h2, true, capture.DefaultLimits)
			setRules(t, l,
				rules.Rule{Kind: rules.Slow, URL: "example.com/late", Delay: 200},
				rules.Rule{Kind: rules.Slow, URL: "example.com/slow", Rate: 200},
				rules.Rule{Kind: rules.Slow, URL: "example.com/stuck", Delay: 60_000},
			)
			c := l.client(h2)
			took := func(path string) time.Duration {
				t.Helper()
				start := time.Now()
				resp, err := c.Get("https://example.com" + path)
				if err != nil {
					t.Fatal(err)
				}
				defer resp.Body.Close()
				if n, err := io.Copy(io.Discard, resp.Body); n != 50_000 || err != nil {
					t.Error(n, err)
				}
				return time.Since(start)
			}
			if d := took("/"); d > 150*time.Millisecond {
				t.Skipf("this machine is too busy: %v", d)
			}
			if d := took("/late"); d < 200*time.Millisecond || d > time.Second {
				t.Errorf("late: %v", d)
			}
			if d := took("/slow"); d < 190*time.Millisecond || d > time.Second {
				t.Errorf("slow: %v", d)
			}
			// Stopping does not wait for a request that is held back.
			go func() {
				if resp, err := c.Get("https://example.com/stuck"); err == nil {
					resp.Body.Close()
				}
			}()
			for l.e.Store.Count() < 4 {
				time.Sleep(time.Millisecond)
			}
			start := time.Now()
			l.e.Close()
			if d := time.Since(start); d > 2*time.Second {
				t.Errorf("stopping took %v", d)
			}
		})
	}
}

func TestNoCache(t *testing.T) {
	l := newLab(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("ETag", `"1"`)
		if r.Header.Get("If-None-Match") != "" {
			w.WriteHeader(304)
			return
		}
		fmt.Fprint(w, r.Header.Get("Cache-Control"))
	}), true, true, capture.DefaultLimits)
	setRules(t, l, rules.Rule{Kind: rules.NoCache, URL: "*"})
	for _, h2 := range []bool{false, true} {
		req, _ := http.NewRequest("GET", "https://example.com/", nil)
		req.Header.Set("If-None-Match", `"1"`)
		resp, err := l.client(h2).Do(req)
		if err != nil {
			t.Fatal(err)
		}
		b, _ := io.ReadAll(resp.Body)
		resp.Body.Close()
		if string(b) != "no-cache" || resp.Header.Get("ETag") != "" || resp.Header.Get("Cache-Control") != "no-store" {
			t.Errorf("h2=%v: %d %q %v", h2, resp.StatusCode, b, resp.Header)
		}
	}
}

func TestReplayWhilePaused(t *testing.T) {
	l := newLab(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {}), true, true, capture.DefaultLimits)
	l.e.Store.Pause(true)
	for _, h2 := range []bool{false, true} {
		resp, err := l.client(h2).Get("https://example.com/")
		if err != nil {
			t.Fatal(err)
		}
		resp.Body.Close()
	}
	if n := l.e.Store.Count(); n != 0 {
		t.Errorf("%d requests were recorded", n)
	}
	for _, h1 := range []bool{false, true} {
		if _, err := l.e.Replay(t.Context(), Replay{Method: "GET", URL: "https://example.com/", HTTP1: h1}); err != nil {
			t.Error(err)
		}
	}
	if n := l.e.Store.Count(); n != 2 {
		t.Errorf("%d requests, want the 2 sent from here", n)
	}
}

// The record tells where the request went, or through which proxy.
func TestServerAddress(t *testing.T) {
	for _, h2 := range []bool{false, true} {
		for _, via := range []bool{false, true} {
			t.Run(fmt.Sprintf("h2=%v via=%v", h2, via), func(t *testing.T) {
				l := newLab(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {}), h2, via, capture.DefaultLimits)
				to, server, proxy := l.srv.URL, l.srv.Listener.Addr().String(), ""
				if via {
					to, server, proxy = "https://example.com/", "", l.clash.ln.Addr().String()
				}
				c := l.client(h2)
				for range 2 { // the second one uses the same connection
					resp, err := c.Get(to)
					if err != nil {
						t.Fatal(err)
					}
					_, _ = io.Copy(io.Discard, resp.Body)
					resp.Body.Close()
				}
				c.CloseIdleConnections()
				n := 0
				for _, r := range l.records(t) {
					if r.Kind != "http" {
						continue
					}
					if n++; r.Server != server || r.Via != proxy {
						t.Errorf("server %q via %q, want %q via %q", r.Server, r.Via, server, proxy)
					}
				}
				if n != 2 {
					t.Errorf("%d records", n)
				}
			})
		}
	}
}

// The record tells what both connections agreed on, and shows the server's own
// certificate.
func TestLink(t *testing.T) {
	for _, h2 := range []bool{false, true} {
		t.Run(fmt.Sprintf("h2=%v", h2), func(t *testing.T) {
			l := newLab(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {}), h2, false, capture.DefaultLimits)
			for range 2 { // each on a connection of its own
				c := l.client(h2)
				resp, err := c.Get(l.srv.URL)
				if err != nil {
					t.Fatal(err)
				}
				resp.Body.Close()
				c.CloseIdleConnections()
			}
			proto := map[bool]string{false: "http/1.1", true: "h2"}[h2]
			for i, r := range l.records(t) {
				k := r.Link
				if k == nil || k.TLS == nil || k.TLS.Cert == nil {
					t.Fatalf("record %d: %+v", r.ID, k)
				}
				if k.ID != int64(i+1) || k.Local != l.e.Addr() || k.Out == "" || k.At.IsZero() {
					t.Errorf("%+v", k)
				}
				if v := k.TLS; v.Version != "TLS 1.3" || v.ClientVersion != "TLS 1.3" || v.Cipher == "" || v.ClientCipher == "" ||
					len(v.Ciphers) == 0 || h2 && v.Proto != proto {
					t.Errorf("%+v", v)
				}
				if c, want := k.TLS.Cert, l.srv.Certificate(); c.Subject.Org != "Acme Co" || c.Serial != want.SerialNumber.Text(16) ||
					len(c.SHA256) != 64 || !slices.Contains(c.Names, "example.com") {
					t.Errorf("%+v", c)
				}
			}
		})
	}
}

func TestOfferedCiphers(t *testing.T) {
	l := greeted(&capture.Link{ID: 1}, &tls.ClientHelloInfo{CipherSuites: []uint16{0x1a1a, 0x1301, 0xc028, 0x0a0a, 0x000a, 0xff85}})
	want := []string{"TLS_AES_128_GCM_SHA256", "TLS_ECDHE_RSA_WITH_AES_256_CBC_SHA384", "TLS_RSA_WITH_3DES_EDE_CBC_SHA", "0xFF85"}
	if l.ID != 1 || !slices.Equal(l.TLS.Ciphers, want) {
		t.Errorf("%q", l.TLS.Ciphers)
	}
}
