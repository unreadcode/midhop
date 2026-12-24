package main

import (
	"maps"
	"net"
	"sync"
	"testing"

	"midhop/internal/ca"
	"midhop/internal/capture"
	"midhop/internal/dial"
	"midhop/internal/engine"
	"midhop/internal/sysproxy"
)

type fakeSystem struct {
	mu sync.Mutex
	s  sysproxy.State
}

func (f *fakeSystem) Get() (sysproxy.State, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	return maps.Clone(f.s), nil
}

func (f *fakeSystem) Set(s sysproxy.State) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	maps.Copy(f.s, s)
	return nil
}

func (f *fakeSystem) value() sysproxy.Entry {
	s, _ := f.Get()
	return s["Wi-Fi/web"]
}

// guards counts guardians and how many are still running.
type guards struct {
	mu            sync.Mutex
	started, live int
	last          *guard
	die           func()
}

func (g *guards) start(string, string) (*guard, error) {
	g.mu.Lock()
	defer g.mu.Unlock()
	g.started++
	g.live++
	gone := make(chan struct{})
	end := sync.OnceFunc(func() {
		g.mu.Lock()
		g.live--
		g.mu.Unlock()
		close(gone)
	})
	g.last, g.die = &guard{gone: gone, stop: end}, end
	return g.last, nil
}

func newTakeover(t *testing.T, proxy string) (*takeover, *fakeSystem, *guards) {
	root, err := ca.Load(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	store, err := capture.Open(t.TempDir(), capture.DefaultLimits)
	if err != nil {
		t.Fatal(err)
	}
	e := &engine.Engine{CA: root, Dialer: &dial.Dialer{}, Store: store}
	if err := e.Listen("127.0.0.1:0"); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { e.Close(); store.Close() })
	f := &fakeSystem{s: sysproxy.State{"Wi-Fi/web": {On: proxy != "", Value: proxy, Scheme: "http"}}}
	g := &guards{}
	return &takeover{backend: f, dir: t.TempDir(), e: e, auto: true, guardian: g.start}, f, g
}

// upstream accepts connections and drops them, like a proxy without a route.
func upstream(t *testing.T) string {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { ln.Close() })
	go func() {
		for {
			c, err := ln.Accept()
			if err != nil {
				return
			}
			c.Close()
		}
	}()
	return ln.Addr().String()
}

func TestSwitchOnAndOff(t *testing.T) {
	proxy := upstream(t)
	to, sys, g := newTakeover(t, proxy)
	for range 3 {
		if err := to.Set(true); err != nil {
			t.Fatal(err)
		}
		if v := sys.value(); to.State() != "on" || !v.On || v.Value != to.e.Addr() {
			t.Fatalf("state %s, system %+v", to.State(), v)
		}
		if u := to.e.Dialer.Current(); u == nil || u.Host != proxy {
			t.Fatalf("upstream %v, want %s", u, proxy)
		}
		if err := to.Set(false); err != nil {
			t.Fatal(err)
		}
		if v := sys.value(); to.State() != "off" || !v.On || v.Value != proxy {
			t.Fatalf("state %s, system %+v", to.State(), v)
		}
		if g.live != 0 {
			t.Fatal("a guardian outlived its takeover")
		}
	}
	if j, _ := sysproxy.Load(to.dir); j != nil {
		t.Error("journal left behind")
	}
}

func TestSwitchBackAfterLosing(t *testing.T) {
	to, sys, _ := newTakeover(t, "")
	if err := to.Set(true); err != nil {
		t.Fatal(err)
	}
	other := upstream(t)
	_ = sys.Set(sysproxy.State{"Wi-Fi/web": {On: true, Value: other, Scheme: "http"}})
	to.set("lost")
	if err := to.Set(true); err != nil {
		t.Fatal(err)
	}
	if u := to.e.Dialer.Current(); u == nil || u.Host != other {
		t.Errorf("upstream %v, want the new owner %s", u, other)
	}
	if err := to.Set(false); err != nil {
		t.Fatal(err)
	}
	if v := sys.value(); v.Value != other {
		t.Errorf("system %+v, want %s back", v, other)
	}
}

func TestGuardianIsReplaced(t *testing.T) {
	to, sys, g := newTakeover(t, "")
	if err := to.Set(true); err != nil {
		t.Fatal(err)
	}
	g.mu.Lock()
	die, first := g.die, g.last
	g.mu.Unlock()
	die()
	waitFor(t, func() bool { to.mu.Lock(); defer to.mu.Unlock(); return to.g != first })
	if err := to.Set(false); err != nil {
		t.Fatal(err)
	}
	if g.started != 2 || g.live != 0 || sys.value().On {
		t.Errorf("started %d, live %d, system %+v", g.started, g.live, sys.value())
	}
}

// A dead upstream must not be put in front of the whole system.
func TestDeadUpstreamIsRefused(t *testing.T) {
	ln, _ := net.Listen("tcp", "127.0.0.1:0")
	dead := ln.Addr().String()
	ln.Close()
	to, sys, g := newTakeover(t, dead)
	if err := to.Set(true); err == nil {
		t.Fatal("took over although the upstream is down")
	}
	if v := sys.value(); v.Value != dead || to.State() != "off" || g.live != 0 || to.e.Dialer.Current() != nil {
		t.Errorf("something was left changed: %+v, %s", v, to.State())
	}
}

func TestNewServiceIsTakenOver(t *testing.T) {
	to, sys, _ := newTakeover(t, "")
	if err := to.Set(true); err != nil {
		t.Fatal(err)
	}
	_ = sys.Set(sysproxy.State{"Ethernet/web": {Scheme: "http"}})
	waitFor(t, func() bool { s, _ := sys.Get(); return s["Ethernet/web"].Value == to.e.Addr() })
	if to.State() != "on" {
		t.Errorf("state %s", to.State())
	}
	if err := to.Set(false); err != nil {
		t.Fatal(err)
	}
	if s, _ := sys.Get(); s["Ethernet/web"].On || s["Wi-Fi/web"].On {
		t.Errorf("not given back: %+v", s)
	}
}
