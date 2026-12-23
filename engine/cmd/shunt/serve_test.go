//go:build !windows

package main

import (
	"context"
	"encoding/json"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"shunt/internal/control"
)

// The tests below run this program as the engine.
func TestMain(m *testing.M) {
	if os.Getenv("SHUNT_TEST_MAIN") == "1" {
		main()
		return
	}
	os.Exit(m.Run())
}

type served struct {
	t    *testing.T
	dir  string
	http *http.Client
}

func newServed(t *testing.T) *served {
	dir, err := os.MkdirTemp("/tmp", "shunt-serve-") // socket paths must be short
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	return &served{t, dir, &http.Client{Transport: &http.Transport{
		DisableKeepAlives: true,
		DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
			return (&net.Dialer{}).DialContext(ctx, "unix", control.Path(dir))
		},
	}}}
}

// start runs an engine as the app does, and returns a channel that is closed
// when it ends.
func (s *served) start(listen string) <-chan struct{} {
	s.t.Helper()
	c := exec.Command(os.Args[0], "serve", "--managed", "--upstream", "direct", "--listen", listen)
	c.Env = append(os.Environ(), "SHUNT_TEST_MAIN=1", "SHUNT_HOME="+s.dir)
	if err := c.Start(); err != nil {
		s.t.Fatal(err)
	}
	gone := make(chan struct{})
	go func() { _ = c.Wait(); close(gone) }()
	s.t.Cleanup(func() { _ = c.Process.Kill(); <-gone })
	return gone
}

func (s *served) addr() string {
	r, err := s.http.Get("http://engine/status")
	if err != nil {
		return ""
	}
	defer r.Body.Close()
	var st control.Status
	_ = json.NewDecoder(r.Body).Decode(&st)
	return st.Addr
}

func (s *served) shutdown(query string) {
	s.t.Helper()
	r, err := s.http.Post("http://engine/shutdown"+query, "", nil)
	if err != nil {
		s.t.Fatal(err)
	}
	r.Body.Close()
}

func ended(t *testing.T, gone <-chan struct{}) {
	t.Helper()
	select {
	case <-gone:
	case <-time.After(10 * time.Second):
		t.Fatal("still running")
	}
}

func TestAppEngineMovesToAnotherPort(t *testing.T) {
	other, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer other.Close()
	s := newServed(t)
	s.start(other.Addr().String())
	waitFor(t, func() bool { return s.addr() != "" })
	if a := s.addr(); a == other.Addr().String() || !strings.HasPrefix(a, "127.0.0.1:") {
		t.Errorf("listens on %s", a)
	}
}

// The previous engine closes its socket first, then gives the system proxy
// back, and frees the port last.
func TestNextEngineWaitsForThePrevious(t *testing.T) {
	s := newServed(t)
	port, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	unlock, err := control.Lock(s.dir, 0)
	if err != nil {
		t.Fatal(err)
	}
	log := filepath.Join(s.dir, "engine.log")
	if err := os.WriteFile(log, []byte("previous"), 0o600); err != nil {
		t.Fatal(err)
	}
	s.start(port.Addr().String())
	time.Sleep(1500 * time.Millisecond)
	if b, _ := os.ReadFile(log); string(b) != "previous" || s.addr() != "" {
		t.Fatalf("it did not wait: %q", b)
	}
	port.Close()
	unlock()
	waitFor(t, func() bool { return s.addr() == port.Addr().String() })
}

func TestOneEnginePerDirectory(t *testing.T) {
	s := newServed(t)
	first := s.start("127.0.0.1:0")
	waitFor(t, func() bool { return s.addr() != "" })
	addr := s.addr()
	ended(t, s.start("127.0.0.1:0"))
	if s.addr() != addr {
		t.Error("the first one was disturbed")
	}
	sessions := func() int {
		list, _ := os.ReadDir(filepath.Join(s.dir, "sessions"))
		return len(list)
	}
	s.shutdown("?keep=1")
	ended(t, first)
	if n := sessions(); n != 1 {
		t.Errorf("%d sessions were kept", n)
	}
	next := s.start("127.0.0.1:0")
	waitFor(t, func() bool { return s.addr() != "" })
	if n := sessions(); n != 1 {
		t.Errorf("%d sessions, although the next engine goes on with the last one", n)
	}
	s.shutdown("")
	ended(t, next)
	if n := sessions(); n != 0 {
		t.Errorf("%d sessions are left after the user quit", n)
	}
}
