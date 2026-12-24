package engine

import (
	"bufio"
	"context"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"midhop/internal/capture"
)

// echoSocket answers every message, and shows what a client has to get right.
func echoSocket(t *testing.T) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/no" {
			http.Error(w, "who are you?", http.StatusUnauthorized)
			return
		}
		if r.URL.Path == "/slow" {
			time.Sleep(200 * time.Millisecond)
		}
		h := r.Header
		if r.Method != "GET" || h.Get("Sec-WebSocket-Version") != "13" || len(h.Get("Sec-WebSocket-Key")) != 24 ||
			h.Get("Sec-WebSocket-Extensions") != "" || h.Get("Sec-WebSocket-Protocol") != "chat" || h.Get("X-A") != "1" {
			t.Errorf("%s %v", r.Method, h)
		}
		c, rw, err := http.NewResponseController(w).Hijack()
		if err != nil {
			t.Error(err)
			return
		}
		defer c.Close()
		fmt.Fprint(c, "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\r\n\x89\x01p")
		for {
			op, data, err := clientFrame(rw.Reader)
			if err != nil {
				return
			}
			switch {
			case r.URL.Path == "/silent" && op == 8:
				continue // does not say goodbye
			case op == 10:
				data = append([]byte("pong "), data...)
				op = 1
			}
			f := []byte{0x80 | op}
			if len(data) < 126 {
				f = append(f, byte(len(data)))
			} else {
				f = binary.BigEndian.AppendUint64(append(f, 127), uint64(len(data)))
			}
			c.Write(append(f, data...))
			if op == 8 || string(data) == "drop" {
				return
			}
		}
	}
}

func clientFrame(br *bufio.Reader) (op byte, data []byte, err error) {
	h := make([]byte, 2)
	if _, err = io.ReadFull(br, h); err != nil {
		return
	}
	if h[1]&0x80 == 0 || h[0]&0x80 == 0 {
		return 0, nil, errors.New("not masked, or not whole")
	}
	n := int(h[1] & 0x7f)
	if n >= 126 {
		ext := make([]byte, map[int]int{126: 2, 127: 8}[n])
		if _, err = io.ReadFull(br, ext); err != nil {
			return
		}
		n = 0
		for _, b := range ext {
			n = n<<8 | int(b)
		}
	}
	rest := make([]byte, 4+n)
	if _, err = io.ReadFull(br, rest); err != nil {
		return
	}
	data = rest[4:]
	for i := range data {
		data[i] ^= rest[i&3]
	}
	return h[0] & 15, data, nil
}

func TestOpenSocket(t *testing.T) {
	for _, tls := range []bool{true, false} {
		t.Run(fmt.Sprint(tls), func(t *testing.T) { testOpenSocket(t, tls) })
	}
}

func testOpenSocket(t *testing.T, tls bool) {
	l, base := newLab(t, echoSocket(t), true, true, capture.DefaultLimits), "wss://example.com"
	if !tls {
		plain := httptest.NewServer(echoSocket(t))
		defer plain.Close()
		base = "ws" + strings.TrimPrefix(plain.URL, "http")
	}
	wait := func(what string, ok func() bool) {
		t.Helper()
		for range 500 {
			if ok() {
				return
			}
			time.Sleep(10 * time.Millisecond)
		}
		t.Fatal("waited in vain:", what)
	}
	open := func(path string) int64 {
		t.Helper()
		id, err := l.e.Replay(t.Context(), Replay{Method: "POST", URL: base + path, Body: "none",
			Header: "X-A: 1\nSec-WebSocket-Key: old\nSec-WebSocket-Extensions: permessage-deflate\nSec-WebSocket-Protocol: chat\nUpgrade: x"})
		if err != nil {
			t.Fatal(err)
		}
		return id
	}
	received := func(id int64) string {
		r, _, err := l.e.Store.Get(id)
		if err != nil || r.Resp.Stored == 0 {
			return ""
		}
		return body(t, l, r.Resp)
	}
	done := func(id int64) func() bool {
		return func() bool { _, ended, _ := l.e.Store.Get(id); return ended && !l.e.Writable(id) }
	}

	id := open("/")
	wait("open", func() bool { return l.e.Writable(id) })
	wait("pong", func() bool { return strings.Contains(received(id), "pong p") })
	long := strings.Repeat("ä", 40000)
	for _, text := range []string{"hello", "", strings.Repeat("b", 300), long} {
		if err := l.e.SendMessage(id, text); err != nil {
			t.Fatal(err)
		}
	}
	wait("echo", func() bool { return strings.HasSuffix(received(id), "hello"+strings.Repeat("b", 300)+long) })
	if err := l.e.CloseSocket(id); err != nil {
		t.Fatal(err)
	}
	if err := l.e.SendMessage(id, "late"); !errors.Is(err, ErrNoSocket) {
		t.Error(err)
	}
	wait("end", done(id))
	if r, _, _ := l.e.Store.Get(id); r.Kind != "websocket" || r.Status != 101 || !strings.HasSuffix(body(t, l, r.Req), long+"\x03\xe8") {
		t.Errorf("%s %d", r.Kind, r.Status)
	}

	id = open("/")
	wait("open", func() bool { return l.e.Writable(id) })
	_ = l.e.SendMessage(id, "drop") // the server hangs up
	wait("hung up", done(id))

	id = open("/silent")
	wait("open", func() bool { return l.e.Writable(id) })
	if err := l.e.CloseSocket(id); err != nil {
		t.Fatal(err)
	}
	wait("end without an answer", done(id))

	id = open("/slow")
	if l.e.Writable(id) || !errors.Is(l.e.SendMessage(id, "early"), ErrNoSocket) {
		t.Error("open without an answer")
	}
	if err := l.e.CloseSocket(id); err != nil {
		t.Fatal(err)
	}
	wait("given up", done(id))

	id = open("/no")
	wait("refused", done(id))
	if r, _, _ := l.e.Store.Get(id); r.Kind != "http" || r.Status != 401 {
		t.Errorf("%s %d", r.Kind, r.Status)
	}
	if err := l.e.SendMessage(id, "x"); !errors.Is(err, ErrNoSocket) {
		t.Error(err)
	}
	wait("nothing left", func() bool {
		n := 0
		l.e.sockets.Range(func(any, any) bool { n++; return true })
		return n == 0
	})
	open("/") // which Close has to end
}

func TestGiveUpBeforeTheServerIsReached(t *testing.T) {
	l := newLab(t, http.NotFoundHandler(), true, true, capture.DefaultLimits)
	silent, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer silent.Close() // takes connections, but never answers a TLS handshake
	ctx, cancel := context.WithTimeout(t.Context(), 100*time.Millisecond)
	defer cancel()
	begin := time.Now()
	if id, err := l.e.Replay(ctx, Replay{Method: "GET", URL: "wss://" + silent.Addr().String() + "/"}); err == nil {
		t.Errorf("opened as %d", id)
	}
	if took := time.Since(begin); took > 3*time.Second {
		t.Errorf("took %s", took)
	}
	l.e.sockets.Range(func(id, _ any) bool { t.Errorf("%v is left", id); return true })
}
