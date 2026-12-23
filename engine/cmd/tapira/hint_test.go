package main

import (
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"
)

// A run that shows nothing has to say why.
func TestHintAfterRun(t *testing.T) {
	to, _, _ := newTakeover(t, "")
	if h := hint(to.e.Store); !strings.Contains(h, "No request came through") {
		t.Errorf("nothing captured: %q", h)
	}
	srv := httptest.NewTLSServer(http.NotFoundHandler())
	defer srv.Close()
	get := func(c *http.Client, to2 string) {
		c.Transport.(*http.Transport).Proxy = http.ProxyURL(&url.URL{Scheme: "http", Host: to.e.Addr()})
		if resp, err := c.Get(to2); err == nil {
			resp.Body.Close()
		}
	}
	plain := httptest.NewServer(http.NotFoundHandler())
	defer plain.Close()
	get(plain.Client(), plain.URL)
	if h := hint(to.e.Store); h != "" {
		t.Errorf("all is well: %q", h)
	}
	get(srv.Client(), srv.URL) // trusts the server's certificate, not ours
	waitFor(t, func() bool { return hint(to.e.Store) != "" })
	if h := hint(to.e.Store); !strings.Contains(h, "127.0.0.1") || !strings.Contains(h, "ca install") || !strings.Contains(h, "--passthrough") {
		t.Errorf("refused: %q", h)
	}
}
