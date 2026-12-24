//go:build !windows

package main

import (
	"context"
	"encoding/json"
	"io"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
	"time"

	"midhop/internal/control"
)

// The tests below run this program as the engine.
func TestMain(m *testing.M) {
	if os.Getenv("MIDHOP_TEST_MAIN") == "1" {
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
	dir, err := os.MkdirTemp("/tmp", "midhop-serve-") // socket paths must be short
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
	c.Env = append(os.Environ(), "MIDHOP_TEST_MAIN=1", "MIDHOP_HOME="+s.dir)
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

func TestAppKeepsItsSession(t *testing.T) {
	s := newServed(t)
	if err := os.WriteFile(filepath.Join(s.dir, "settings.json"), []byte(`{"upstream": "direct", "keep_session": true}`), 0o600); err != nil {
		t.Fatal(err)
	}
	status := func() (st control.Status) {
		r, err := s.http.Get("http://engine/status")
		if err != nil {
			t.Fatal(err)
		}
		defer r.Body.Close()
		_ = json.NewDecoder(r.Body).Decode(&st)
		return st
	}
	list := func() string {
		r, err := s.http.Get("http://engine/records?limit=10")
		if err != nil {
			t.Fatal(err)
		}
		defer r.Body.Close()
		b, _ := io.ReadAll(r.Body)
		return strings.Join(regexp.MustCompile(`/n\d`).FindAllString(string(b), -1), " ")
	}
	next := func() <-chan struct{} {
		gone := s.start("127.0.0.1:0")
		waitFor(t, func() bool { return s.addr() != "" })
		return gone
	}
	gone := next()
	har := `{"log": {"entries": [{"request": {"url": "http://a.test/n1"}}, {"request": {"url": "http://a.test/n2"}}, {"request": {"url": "http://a.test/n3"}}]}}`
	r, err := s.http.Post("http://engine/har", "", strings.NewReader(har))
	if err != nil {
		t.Fatal(err)
	}
	r.Body.Close()
	s.shutdown("?after=1")
	ended(t, gone)
	gone = next()
	if got := list(); got != "/n2 /n3" || status().Restored != 0 {
		t.Errorf("%q %+v", got, status())
	}
	s.shutdown("?after=2")
	ended(t, gone)
	if left, _ := os.ReadDir(filepath.Join(s.dir, "sessions")); len(left) != 0 {
		t.Error("what was cleared is still there")
	}
}

// The guardian runs under its own name where there is one that works.
func TestGuardianName(t *testing.T) {
	script := func(path, who string) {
		body := "#!/bin/sh\necho " + who + " > \"$MIDHOP_HOME/who\"\necho ready\ncat > /dev/null\n"
		if who == "" {
			body = "#!/bin/sh\nexit 1\n"
		}
		if err := os.WriteFile(path, []byte(body), 0o700); err != nil {
			t.Fatal(err)
		}
	}
	for _, c := range []struct {
		name, want string
		add        func(path string)
	}{
		{"named", "guardian", func(p string) { script(p, "guardian") }},
		{"missing", "engine", func(string) {}},
		{"broken", "engine", func(p string) { script(p, "") }},
	} {
		t.Run(c.name, func(t *testing.T) {
			dir := t.TempDir()
			exe := filepath.Join(dir, "midhop-engine")
			script(exe, "engine")
			c.add(filepath.Join(dir, "midhop-guardian"))
			g, err := startGuardianBeside(exe, dir, "id")
			if err != nil {
				t.Fatal(err)
			}
			g.stop()
			got, _ := os.ReadFile(filepath.Join(dir, "who"))
			if strings.TrimSpace(string(got)) != c.want {
				t.Errorf("ran %q, want %q", got, c.want)
			}
		})
	}
}
