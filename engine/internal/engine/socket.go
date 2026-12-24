package engine

import (
	"bufio"
	"crypto/rand"
	"encoding/base64"
	"encoding/binary"
	"errors"
	"io"
	"net"
	"net/http"
	"sync"
	"time"
)

// ErrNoSocket means that a record has no WebSocket that can be written to.
var ErrNoSocket = errors.New("this WebSocket is not open, or was not opened from here")

const socketWait = 10 * time.Second // for a message to leave, or for the other end to say goodbye

// socket is the client's end of a WebSocket that the user opened from here.
// The proxy captures what passes, so this end only has to keep to the
// protocol: it writes frames, answers pings, and ends the connection in order.
type socket struct {
	mu      sync.Mutex
	conn    net.Conn // below TLS
	body    io.ReadWriteCloser
	cancel  func() // gives up while it is not open yet
	open    bool
	closing bool
	ended   bool
}

// own are the fields of a handshake that the client has to make itself.
var own = map[string]bool{
	"Sec-Websocket-Key": true, "Sec-Websocket-Version": true, "Sec-Websocket-Extensions": true, "Sec-Websocket-Accept": true,
}

// asSocket turns a request into a handshake. It offers no compression.
func asSocket(req *http.Request) {
	for name := range own {
		req.Header.Del(name)
	}
	var key [16]byte
	_, _ = rand.Read(key[:])
	req.Header.Set("Connection", "Upgrade")
	req.Header.Set("Upgrade", "websocket")
	req.Header.Set("Sec-WebSocket-Version", "13")
	req.Header.Set("Sec-WebSocket-Key", base64.StdEncoding.EncodeToString(key[:]))
}

// write sends one whole message; mu is held.
func (s *socket) write(op byte, data []byte) error {
	f := make([]byte, 0, len(data)+14)
	f = append(f, 0x80|op)
	switch n := len(data); {
	case n < 126:
		f = append(f, 0x80|byte(n))
	case n < 1<<16:
		f = binary.BigEndian.AppendUint16(append(f, 0x80|126), uint16(n))
	default:
		f = binary.BigEndian.AppendUint64(append(f, 0x80|127), uint64(n))
	}
	var mask [4]byte
	_, _ = rand.Read(mask[:])
	f = append(f, mask[:]...)
	for i, b := range data {
		f = append(f, b^mask[i&3])
	}
	_ = s.conn.SetWriteDeadline(time.Now().Add(socketWait))
	_, err := s.body.Write(f)
	if err != nil {
		s.body.Close() // part of a frame may be out
	}
	return err
}

func (s *socket) send(op byte, data []byte) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if !s.open || s.closing {
		return ErrNoSocket
	}
	s.closing = op == 8
	return s.write(op, data)
}

// giveUp ends a socket that is still to open, and tells whether it was one.
func (s *socket) giveUp() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.open || s.ended || s.closing {
		return false
	}
	s.closing = true
	s.cancel()
	return true
}

// run reads until the connection ends.
func (s *socket) run() {
	defer s.body.Close()
	br := bufio.NewReader(s.body)
	for {
		var h [8]byte
		if _, err := io.ReadFull(br, h[:2]); err != nil {
			return
		}
		op, n := h[0]&15, uint64(h[1]&0x7f)
		masked := h[1]&0x80 != 0 // which a server must not do
		size := 0
		switch n {
		case 126:
			size = 2
		case 127:
			size = 8
		}
		if size > 0 {
			if _, err := io.ReadFull(br, h[:size]); err != nil {
				return
			}
			if n = uint64(binary.BigEndian.Uint16(h[:])); size == 8 {
				n = binary.BigEndian.Uint64(h[:])
			}
		}
		if masked || n > 1<<62 || op >= 8 && n > 125 {
			return
		}
		if op < 8 {
			if _, err := io.CopyN(io.Discard, br, int64(n)); err != nil {
				return
			}
			continue
		}
		data := make([]byte, n)
		if _, err := io.ReadFull(br, data); err != nil {
			return
		}
		switch op {
		case 8:
			_ = s.send(8, data[:min(n, 2)]) // unless this end began
			return
		case 9:
			_ = s.send(10, data)
		}
	}
}

func (e *Engine) socket(id int64) *socket {
	if s, ok := e.sockets.Load(id); ok {
		return s.(*socket)
	}
	return nil
}

// Writable tells whether the user can send messages over the WebSocket of a
// record.
func (e *Engine) Writable(id int64) bool {
	s := e.socket(id)
	if s == nil {
		return false
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.open && !s.closing
}

// SendMessage sends a text over the WebSocket of a record.
func (e *Engine) SendMessage(id int64, text string) error {
	if s := e.socket(id); s != nil {
		return s.send(1, []byte(text))
	}
	return ErrNoSocket
}

// CloseSocket says goodbye, and ends the connection if there is no answer. One
// that is not open yet is given up.
func (e *Engine) CloseSocket(id int64) error {
	s := e.socket(id)
	if s == nil {
		return ErrNoSocket
	}
	if s.giveUp() {
		e.Store.Touch()
		return nil
	}
	if err := s.send(8, []byte{1000 >> 8, 1000 & 0xff}); err != nil {
		return err
	}
	e.Store.Touch()
	time.AfterFunc(socketWait/5, func() { s.body.Close() })
	return nil
}

// keep lets the user reach a socket by the ID of its record, unless it has
// ended already.
func (e *Engine) keep(id int64, s *socket) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if !s.ended {
		e.sockets.Store(id, s)
		e.Store.Touch()
	}
}

// follow serves an open socket to its end.
func (e *Engine) follow(s *socket, body io.ReadWriteCloser) {
	s.mu.Lock()
	if s.closing { // given up just now
		s.mu.Unlock()
		body.Close()
		return
	}
	s.body, s.open = body, true
	s.mu.Unlock()
	e.Store.Touch()
	s.run()
}

// forget ends the life of a socket, whether it was ever open or not.
func (e *Engine) forget(s *socket) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.open, s.ended = false, true
	e.sockets.Range(func(id, other any) bool {
		if other == s {
			e.sockets.Delete(id)
		}
		return true
	})
	e.Store.Touch()
}
