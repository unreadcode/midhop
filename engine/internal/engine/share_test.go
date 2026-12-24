package engine

import (
	"io"
	"net"
	"net/http"
	"testing"
	"time"

	"midhop/internal/dial"
)

// ownIP returns an address of this machine that is not loopback.
func ownIP(t *testing.T) string {
	list, _ := net.InterfaceAddrs()
	for _, a := range list {
		if n, ok := a.(*net.IPNet); ok && n.IP.To4() != nil && !n.IP.IsLoopback() && !n.IP.IsLinkLocalUnicast() {
			return n.IP.String()
		}
	}
	t.Skip("no network")
	return ""
}

func TestShare(t *testing.T) {
	ip := ownIP(t)
	e := &Engine{Dialer: &dial.Dialer{}}
	if err := e.Listen("127.0.0.1:0"); err != nil {
		t.Fatal(err)
	}
	closed := false
	defer func() {
		if !closed {
			e.Close()
		}
	}()
	want := net.JoinHostPort(ip, port(e.Addr()))
	ping := func(addr string) error {
		c := http.Client{Timeout: 3 * time.Second, Transport: &http.Transport{DisableKeepAlives: true}}
		r, err := c.Get("http://" + addr + PingPath)
		if err != nil {
			return err
		}
		defer r.Body.Close()
		if b, _ := io.ReadAll(r.Body); string(b) != e.ID {
			t.Errorf("%s answered %q", addr, b)
		}
		return nil
	}
	if ping(want) == nil {
		t.Fatal("shared without being asked")
	}
	for _, bad := range []string{"0.0.0.0", "::", "127.0.0.1", "nonsense", "192.0.2.1"} {
		if e.Share(bad) == nil || e.Shared() != "" {
			t.Errorf("%s was shared", bad)
		}
	}
	if err := e.Share(ip); err != nil {
		t.Fatal(err)
	}
	if e.Shared() != want || ping(want) != nil || ping(e.Addr()) != nil {
		t.Fatalf("not reachable at %s", want)
	}
	if err := e.Share(ip); err != nil {
		t.Errorf("the same again: %v", err)
	}
	dialed := func(addr string) net.Conn {
		c, err := net.Dial("tcp", addr)
		if err != nil {
			t.Fatal(err)
		}
		return c
	}
	// Windows takes seconds to find a port closed, so the time starts here.
	read := func(c net.Conn) error {
		_ = c.SetDeadline(time.Now().Add(300 * time.Millisecond))
		_, err := c.Read(make([]byte, 1))
		return err
	}
	open := dialed(want)
	defer open.Close()
	local := dialed(e.Addr())
	defer local.Close()
	time.Sleep(50 * time.Millisecond)
	if err := e.Share(""); err != nil {
		t.Fatal(err)
	}
	if ping(want) == nil || e.Shared() != "" {
		t.Error("still shared")
	}
	if err := read(open); isTimeout(err) {
		t.Error("a connection of another device stays open")
	}
	if err := read(local); !isTimeout(err) {
		t.Errorf("a local connection was dropped: %v", err)
	}
	if err := e.Share(ip); err != nil {
		t.Fatal(err)
	}
	e.Close()
	closed = true
	if ping(want) == nil {
		t.Error("still shared after the end")
	}
}

func isTimeout(err error) bool {
	ne, ok := err.(net.Error)
	return ok && ne.Timeout()
}
