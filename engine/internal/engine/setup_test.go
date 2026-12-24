package engine

import (
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"midhop/internal/capture"
)

// The first request on a connection tells how it came about, and the others
// that it was there already.
func TestSetup(t *testing.T) {
	answer := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		time.Sleep(20 * time.Millisecond)
		io.WriteString(w, "ok")
	})
	for _, c := range []struct {
		name         string
		h2, viaClash bool
	}{{"h1", false, false}, {"h2", true, false}, {"h1 upstream", false, true}, {"h2 upstream", true, true}} {
		t.Run(c.name, func(t *testing.T) {
			l := newLab(t, answer, c.h2, c.viaClash, capture.Limits{})
			client, url := l.client(c.h2), l.srv.URL
			if c.viaClash {
				_, port, _ := net.SplitHostPort(l.srv.Listener.Addr().String())
				l.clash.hosts.Store("example.com", l.srv.Listener.Addr().String())
				url = "https://example.com:" + port
			}
			for range 2 {
				resp, err := client.Get(url)
				if err != nil {
					t.Fatal(err)
				}
				io.Copy(io.Discard, resp.Body)
				resp.Body.Close()
			}
			rs := l.records(t)
			if len(rs) != 2 {
				t.Fatal(rs)
			}
			s := rs[0].Setup
			if s == nil || rs[0].Reused || s.At >= 0 || s.Connect <= 0 || s.TLS <= 0 || (s.Tunnel > 0) != c.viaClash || s.DNS != 0 {
				t.Errorf("%+v", s)
			}
			if rs[1].Setup != nil || !rs[1].Reused {
				t.Errorf("%+v %v", rs[1].Setup, rs[1].Reused)
			}
		})
	}

	// Without a tunnel, one connects while the request waits.
	srv := httptest.NewServer(answer)
	defer srv.Close()
	_, port, _ := net.SplitHostPort(srv.Listener.Addr().String())
	l := newLab(t, answer, false, false, capture.Limits{})
	client := l.client(false)
	for _, url := range []string{"http://localhost:" + port, "http://127.0.0.1:1"} {
		resp, err := client.Get(url)
		if err != nil {
			t.Fatal(err)
		}
		io.Copy(io.Discard, resp.Body)
		resp.Body.Close()
	}
	rs := l.records(t)
	s := rs[0].Setup
	if s == nil || s.At < 0 || s.DNS <= 0 || s.Connect <= 0 || s.TLS+s.Tunnel != 0 || s.At+s.Total() > rs[0].FirstByte-20000 {
		t.Errorf("%+v %d", s, rs[0].FirstByte)
	}
	if s := rs[1].Setup; rs[1].Error == "" || s == nil || s.Connect <= 0 {
		t.Errorf("%q %+v", rs[1].Error, s)
	}
}
