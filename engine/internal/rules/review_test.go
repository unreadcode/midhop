package rules

import (
	"bytes"
	"strings"
	"testing"
)

func TestCoversHostsAndPathsApart(t *testing.T) {
	for _, c := range []struct {
		rule, url string
		want      bool
	}{
		{"*.example.com/*", "https://www.example.com/a", true},
		{"*.example.com/*", "https://tracker.test/c?u=https://www.example.com/home", false},
		{"*example.com*", "https://www.example.com/a", true},
		{"example.com*", "https://example.com/a/b?c", true},
		{"*://example.com/a", "http://example.com/a?x", true},
		{"*/users", "https://example.com/v1/users", true},
		{"*/v1/users", "https://example.com/v1/users?x=1", true},
		{"*login*", "https://example.com/v1/login", true},
		{"wss://example.com/*", "https://example.com/ws", true},
		{"ws://example.com/*", "https://example.com/ws", false},
		{"https://example.com/*", "wss://example.com/ws", true},
		{"localhost:*/x", "http://localhost:3000/x", true},
	} {
		s := new(Set)
		if err := s.Replace([]Rule{{On: true, Kind: Block, URL: c.rule}}); err != nil {
			t.Fatal(err)
		}
		if got := s.Match("GET", c.url).Block != nil; got != c.want {
			t.Errorf("%s for %s: %v", c.rule, c.url, got)
		}
	}
}

func TestMapRemoteWithStarInHost(t *testing.T) {
	for _, from := range []string{"*.example.com/api/*", "*://www.example.com/api/*"} {
		s := new(Set)
		if err := s.Replace([]Rule{{On: true, Kind: MapRemote, URL: from, To: "http://localhost:3000/v2/*"}}); err != nil {
			t.Fatal(err)
		}
		if got := s.Match("GET", "https://www.example.com/api/foo").To; got != "http://localhost:3000/v2/foo" {
			t.Errorf("%s: %s", from, got)
		}
	}
}

func TestRewriteStopsAtTheLimit(t *testing.T) {
	r := Rule{Kind: Body, URL: "*", Find: "a", Regexp: true, Value: strings.Repeat("b", 200)}
	if err := r.check(); err != nil {
		t.Fatal(err)
	}
	if _, err := r.Rewrite(bytes.Repeat([]byte("a"), 1<<20), 1<<20); err == nil {
		t.Error("accepted")
	}
	r = Rule{Kind: Body, URL: "*", Find: "(x)(y)?", Regexp: true, Value: "<$2$1>"}
	if err := r.check(); err != nil {
		t.Fatal(err)
	}
	if out, err := r.Rewrite([]byte("axybxc"), 100); err != nil || string(out) != "a<yx>b<x>c" {
		t.Errorf("%q %v", out, err)
	}
}
