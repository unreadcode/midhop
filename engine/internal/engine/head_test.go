package engine

import (
	"bufio"
	"fmt"
	"io"
	"net"
	"net/http"
	"testing"
	"time"

	"tapira/internal/ca"
	"tapira/internal/capture"
	"tapira/internal/dial"
)

// The answer to HEAD has no body, whatever its header says, so the connection
// must go on and in step.
func TestHeadKeepsTheConnection(t *testing.T) {
	origin, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer origin.Close()
	go func() {
		for {
			c, err := origin.Accept()
			if err != nil {
				return
			}
			go func() {
				defer c.Close()
				br := bufio.NewReader(c)
				for {
					r, err := http.ReadRequest(br)
					if err != nil {
						return
					}
					switch r.URL.Path {
					case "/chunked":
						fmt.Fprint(c, "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n")
					case "/bare":
						fmt.Fprint(c, "HTTP/1.1 200 OK\r\nEtag: e\r\n\r\n")
					case "/length":
						fmt.Fprint(c, "HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\n")
					default:
						fmt.Fprint(c, "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok")
					}
				}
			}()
		}
	}()
	dir := t.TempDir()
	root, err := ca.Load(dir)
	if err != nil {
		t.Fatal(err)
	}
	store, err := capture.Open(dir, capture.DefaultLimits)
	if err != nil {
		t.Fatal(err)
	}
	defer store.Close()
	e := &Engine{CA: root, Dialer: &dial.Dialer{}, Store: store}
	if err := e.Listen("127.0.0.1:0"); err != nil {
		t.Fatal(err)
	}
	defer e.Close()
	c, err := net.Dial("tcp", e.Addr())
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	_ = c.SetDeadline(time.Now().Add(5 * time.Second))
	br := bufio.NewReader(c)
	for _, path := range []string{"/chunked", "/bare", "/length"} {
		for _, method := range []string{"HEAD", "GET"} {
			if method == "GET" {
				path = "/after"
			}
			fmt.Fprintf(c, "%s http://%s%s HTTP/1.1\r\nHost: a\r\n\r\n", method, origin.Addr(), path)
			resp, err := http.ReadResponse(br, &http.Request{Method: method})
			if err != nil {
				t.Fatalf("%s %s: %v", method, path, err)
			}
			if b, err := io.ReadAll(resp.Body); err != nil || method == "GET" && string(b) != "ok" {
				t.Fatalf("%s %s: %q %v", method, path, b, err)
			}
		}
	}
}
