package main

import (
	"net"
	"testing"

	"tapira/internal/control"
	"tapira/internal/dial"
	"tapira/internal/sysproxy"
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

// Whoever changes the settings starts from what Get returns.
func TestRefusedSettingsChangeNothing(t *testing.T) {
	to, _, _ := newTakeover(t, upstream(t))
	s, _ := loadSettings(to.dir)
	if err := s.Set(control.Settings{Upstream: "direct", Passthrough: []string{"bank.test"}}, to, to.e); err != nil {
		t.Fatal(err)
	}
	in := s.Get()
	in.Passthrough[0] = "not a host"
	if err := s.Set(in, to, to.e); err == nil {
		t.Error("accepted")
	}
	if got := s.Get().Passthrough; got[0] != "bank.test" {
		t.Errorf("%q", got)
	}
}

func TestPassthroughChangesWhileTheUpstreamIsDown(t *testing.T) {
	ln, _ := net.Listen("tcp", "127.0.0.1:0")
	dead := "http://" + ln.Addr().String()
	to, _, _ := newTakeover(t, upstream(t))
	s, _ := loadSettings(to.dir)
	s.now.Upstream = dead
	ln.Close()
	if err := s.Set(control.Settings{Upstream: dead, Passthrough: []string{"bank.test"}}, to, to.e); err != nil {
		t.Error(err)
	}
	if got := s.Get().Passthrough; len(got) != 1 {
		t.Errorf("%q", got)
	}
	if err := s.Set(control.Settings{Upstream: dead + "0"}, to, to.e); err == nil {
		t.Error("accepted a new upstream that is down")
	}
}

// The app reaches its settings only through a running engine.
func TestAppStartsWithoutItsUpstream(t *testing.T) {
	ln, _ := net.Listen("tcp", "127.0.0.1:0")
	dead := "http://" + ln.Addr().String()
	ln.Close()
	o := options{listen: "127.0.0.1:0", upstream: dead}
	if _, err := start(o, t.TempDir(), sysproxy.State{}); err == nil {
		t.Error("a command goes on although its upstream is down")
	}
	o.managed = true
	e, err := start(o, t.TempDir(), sysproxy.State{})
	if err != nil {
		t.Fatal(err)
	}
	defer func() { e.Close(); e.Store.Close() }()
	if !e.Dialer.Down() {
		t.Error("the upstream is not reported as down")
	}
}
