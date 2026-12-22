package main

import (
	"testing"

	"shunt/internal/control"
	"shunt/internal/dial"
)

func TestSettings(t *testing.T) {
	proxy, other := upstream(t), upstream(t)
	to, _, _ := newTakeover(t, proxy)
	s, err := loadSettings(to.dir)
	if err != nil {
		t.Fatal(err)
	}
	current := func() string {
		if u := to.e.Dialer.Current(); u != nil {
			return u.Host
		}
		return ""
	}
	set := func(up string, want string) {
		t.Helper()
		if err := s.Set(control.Settings{Upstream: up, Passthrough: []string{" bank.test ", ""}}, to, to.e); err != nil {
			t.Fatal(up, err)
		}
		if got := current(); got != want {
			t.Errorf("%s: %q, want %q", up, got, want)
		}
	}
	set("auto", proxy)
	set("socks5://"+other, other)
	set("direct", "")
	// While it holds the system proxy, "auto" still means the one before.
	if err := to.Set(true); err != nil || current() != "" {
		t.Fatal(err, current())
	}
	set("auto", proxy)
	if err := to.Set(false); err != nil {
		t.Fatal(err)
	}
	if err := s.Set(control.Settings{Upstream: to.e.Addr()}, to, to.e); err == nil || current() != proxy {
		t.Error("accepted itself as the upstream")
	}
	if err := s.Set(control.Settings{Upstream: "auto", Passthrough: []string{"https://a"}}, to, to.e); err == nil {
		t.Error("accepted an address as a host")
	}
	again, err := loadSettings(to.dir)
	if err != nil {
		t.Fatal(err)
	}
	if g := again.Get(); g.Upstream != "auto" || !dial.Match(g.Passthrough, "www.bank.test") {
		t.Errorf("%+v", g)
	}
}
