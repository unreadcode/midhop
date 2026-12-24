package engine

import (
	"bufio"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"strconv"
	"testing"

	"midhop/internal/capture"
)

// The operation is known although the protocol only comes with the answer.
func TestGraphQLWebSocket(t *testing.T) {
	const msg = `{"id":"1","type":"subscribe","payload":{"query":"subscription On { m }"}}`
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		c, rw, _ := http.NewResponseController(w).Hijack()
		defer c.Close()
		io.WriteString(c, "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Protocol: graphql-transport-ws\r\n\r\n")
		io.CopyN(io.Discard, rw, int64(len(msg)+6))
		c.Write([]byte{0x88, 0})
	}))
	defer srv.Close()
	l := newLab(t, http.NotFoundHandler(), false, false, capture.DefaultLimits)
	p := freePort(t)
	if failed := l.e.SetReverse([]Reverse{{Port: p, To: srv.URL}}); len(failed) > 0 {
		t.Fatal(failed)
	}
	c, err := net.Dial("tcp", "127.0.0.1:"+strconv.Itoa(p))
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	io.WriteString(c, "GET /ws HTTP/1.1\r\nHost: x\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n\r\n")
	br := bufio.NewReader(c)
	if _, err := http.ReadResponse(br, nil); err != nil {
		t.Fatal(err)
	}
	mask := [4]byte{1, 2, 3, 4}
	f := append([]byte{0x81, 0x80 | byte(len(msg))}, mask[:]...)
	for i := range len(msg) {
		f = append(f, msg[i]^mask[i&3])
	}
	c.Write(f)
	io.ReadAll(br)
	if rs := l.records(t); len(rs) != 1 || rs[0].Op != "subscription On" {
		t.Errorf("%+v", rs)
	}
}
