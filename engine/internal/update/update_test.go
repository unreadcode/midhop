package update

import (
	"context"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"testing"

	"midhop/internal/dial"
)

const list = `[
	{"tag_name": "v0.4.0", "draft": true},
	{"tag_name": "v0.3.0-preview.2", "prerelease": true},
	{"tag_name": "v0.3.0-preview.10", "prerelease": true},
	{"tag_name": "v0.2.0"},
	{"tag_name": "v0.2.1/../../evil"},
	{"tag_name": "nightly"},
	{"tag_name": "v0.10.0-rc.1"},
	{"tag_name": "v0.1.0"}
]`

func TestNewer(t *testing.T) {
	asked := 0
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		asked++
		if r.UserAgent() != "Midhop" {
			t.Errorf("says %q about itself", r.UserAgent())
		}
		io.WriteString(w, list)
	}))
	defer srv.Close()
	for current, want := range map[string]string{
		"v0.1.0":            "0.2.0", // no previews, whether GitHub or the tag calls it one
		"v0.2.0":            "",
		"v0.9.0":            "",
		"v0.1.0-preview.1":  "0.10.0-rc.1",
		"v0.10.0-rc.1":      "",
		"v0.11.0-preview.1": "",
	} {
		got, err := (&Checker{Current: current, Dialer: &dial.Dialer{}, from: srv.URL}).Newer(context.Background())
		page := ""
		if want != "" {
			page = "https://github.com/unreadcode/midhop/releases/tag/v" + want
		}
		if err != nil || got.Version != want || got.URL != page {
			t.Errorf("after %s: %+v, %v; want %q", current, got, err, want)
		}
	}
	asked = 0
	for _, own := range []string{"dev", "", "v1.2", "cd82071"} {
		if got, err := (&Checker{Current: own, Dialer: &dial.Dialer{}, from: srv.URL}).Newer(context.Background()); err != nil || got != (Release{}) {
			t.Errorf("%q: %+v, %v", own, got, err)
		}
	}
	if asked != 0 {
		t.Error("a build without a release asked for one")
	}
}

func TestNewerFails(t *testing.T) {
	for _, h := range []http.HandlerFunc{
		func(w http.ResponseWriter, _ *http.Request) { http.Error(w, "rate limit", http.StatusForbidden) },
		func(w http.ResponseWriter, _ *http.Request) { io.WriteString(w, "<html>") },
	} {
		srv := httptest.NewServer(h)
		if got, err := (&Checker{Current: "v0.1.0", Dialer: &dial.Dialer{}, from: srv.URL}).Newer(context.Background()); err == nil {
			t.Errorf("no error, but %+v", got)
		}
		srv.Close()
	}
}

// The question goes out like all other traffic, with the name unresolved.
func TestNewerGoesThroughTheUpstream(t *testing.T) {
	var method, host string
	up := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		method, host = r.Method, r.Host
		http.Error(w, "no", http.StatusBadGateway)
	}))
	defer up.Close()
	u, err := url.Parse(up.URL)
	if err != nil {
		t.Fatal(err)
	}
	if _, err = (&Checker{Current: "v0.1.0", Dialer: &dial.Dialer{Upstream: u}}).Newer(context.Background()); err == nil {
		t.Error("no error")
	}
	if method != http.MethodConnect || host != "api.github.com:443" {
		t.Errorf("the upstream got %s %s", method, host)
	}
}

func TestCompare(t *testing.T) {
	order := []string{"0.1.0-1", "0.1.0-2", "0.1.0-alpha", "0.1.0-alpha.1", "0.1.0-alpha.beta", "0.1.0-preview.2", "0.1.0-preview.10", "0.1.0", "0.1.1-a", "0.1.1", "0.2.0", "0.10.0", "1.0.0"}
	for i, a := range order {
		for j, b := range order {
			x, ok := parse(a)
			y, ok2 := parse(b)
			want := 0
			if i < j {
				want = -1
			} else if i > j {
				want = 1
			}
			if got := compare(x, y); !ok || !ok2 || got != want {
				t.Errorf("compare(%s, %s) = %d, want %d", a, b, got, want)
			}
		}
	}
}
