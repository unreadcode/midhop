package dial

import (
	"context"
	"errors"
	"io"
	"net"
	"net/url"
	"testing"
)

// The host name must reach a SOCKS5 upstream unresolved, or fake-ip and
// domain rules stop working.
func TestSOCKSSendsHostName(t *testing.T) {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	got := make(chan string, 1)
	go func() {
		c, err := ln.Accept()
		if err != nil {
			return
		}
		defer c.Close()
		b := make([]byte, 262)
		io.ReadFull(c, b[:3])
		c.Write([]byte{5, 0})
		io.ReadFull(c, b[:5])
		n := int(b[4])
		typ := b[3]
		io.ReadFull(c, b[:n+2])
		if typ == 3 {
			got <- string(b[:n])
		} else {
			got <- "resolved locally"
		}
		c.Write([]byte{5, 0, 0, 1, 0, 0, 0, 0, 0, 0, 'o', 'k'})
	}()
	d := &Dialer{Upstream: &url.URL{Scheme: "socks5", Host: ln.Addr().String()}}
	c, err := d.Dial(context.Background(), "no-such-host.invalid:443")
	if err != nil {
		t.Fatal(err)
	}
	b := make([]byte, 2)
	if _, err := io.ReadFull(c, b); err != nil || string(b) != "ok" {
		t.Fatal(string(b), err)
	}
	if h := <-got; h != "no-such-host.invalid" {
		t.Fatal(h)
	}
}

func TestMatch(t *testing.T) {
	rules := []string{"localhost", ".corp.example", "*.lab", "10.0.0.0/8", "::1"}
	for h, want := range map[string]bool{
		"localhost": true, "a.corp.example": true, "corp.example": true, "xcorp.example": false,
		"a.lab": true, "10.2.3.4": true, "11.0.0.1": false, "198.18.0.5": false, "::1": true, "Example.com": false,
	} {
		if Match(rules, h) != want {
			t.Errorf("%s: want %v", h, want)
		}
	}
}

func TestTimesOfAnUnknownHost(t *testing.T) {
	_, err := new(Dialer).Dial(context.Background(), "no-such-host.invalid:443")
	var de *Error
	if !errors.As(err, &de) || de.Times.DNS <= 0 || de.Times.Connect != 0 {
		t.Fatalf("%v %+v", err, de)
	}
}
