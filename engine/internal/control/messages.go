package control

import (
	"bytes"
	"errors"
	"io"
	"net/http"

	"midhop/internal/capture"
	"midhop/internal/content"
)

const (
	maxShown    = 64 << 10 // bytes of one message in a list
	maxInflated = 16 << 20 // bytes a compressed stream may grow to
)

// Message is a server-sent event or a WebSocket message.
type Message struct {
	At     int64  `json:"at_us"` // after the request started, or -1 if unknown
	Client bool   `json:"client,omitempty"`
	Op     byte   `json:"op,omitempty"` // of the WebSocket frame
	Event  string `json:"event,omitempty"`
	ID     string `json:"id,omitempty"`
	Size   int    `json:"size"`
	Data   []byte `json:"data"` // the start of it, if Size is larger

	Call *capture.SocketCall `json:"call,omitempty"` // of GraphQL over a WebSocket
}

func (m *Message) set(data []byte) {
	m.Size = len(data)
	m.Data = bytes.Clone(data[:min(len(data), maxShown)]) // lets go of the rest
}

// page counts all messages and keeps those asked for.
type page struct {
	from, limit, total int64
	whole              bool // keep long messages completely
	list               []Message
}

// wants tells whether the next message is one of those asked for.
func (p *page) wants() bool { return p.total >= p.from && int64(len(p.list)) < p.limit }

func (p *page) add(m Message, data []byte) {
	if p.wants() {
		if m.set(data); p.whole {
			m.Data = bytes.Clone(data)
		}
		p.list = append(p.list, m)
	}
	p.total++
}

// messages lists the events of a stream or the messages of a WebSocket.
func (e *Engine) messages(w http.ResponseWriter, r *http.Request) {
	offset, err1 := number(r, "offset", 0)
	limit, err2 := number(r, "limit", 100)
	if err := errors.Join(err1, err2); err != nil {
		fail(w, http.StatusBadRequest, err)
		return
	}
	rec, _, ok := e.find(w, r)
	if !ok {
		return
	}
	p := &page{from: offset, limit: min(limit, maxPage), list: []Message{}}
	var err error
	if rec.Kind == "websocket" {
		err = e.webSocket(&rec, p)
	} else {
		err = e.eventStream(&rec, p)
	}
	if err != nil {
		fail(w, http.StatusGone, err)
		return
	}
	send(w, map[string]any{"total": p.total, "messages": p.list})
}

// load reads a stored body, which the storage limit keeps small.
func (e *Engine) load(b *capture.Body) ([]byte, error) {
	rc := b.Open(e.Store.Dir)
	defer rc.Close()
	return io.ReadAll(rc)
}

func (e *Engine) eventStream(rec *capture.Record, p *page) error {
	data, err := e.load(&rec.Resp)
	if err != nil {
		return err
	}
	at := arrival(rec.Resp.Extents)
	if enc := rec.Resp.Encoding(rec.RespHeader); enc != "" {
		d := content.Decoder(enc, bytes.NewReader(data))
		if d == nil {
			return nil
		}
		data, _ = io.ReadAll(io.LimitReader(d, maxInflated)) // a cut stream still has its start
		at = func(int) int64 { return -1 }
	}
	parseEvents(data, at, p)
	return nil
}

// arrival tells when the byte at an offset came in. It is asked in order.
func arrival(ext []capture.Extent) func(int) int64 {
	i, end := 0, 0
	if len(ext) > 0 {
		end = ext[0].Len
	}
	return func(off int) int64 {
		for i < len(ext)-1 && off >= end {
			i++
			end += ext[i].Len
		}
		if i >= len(ext) {
			return -1
		}
		return ext[i].At
	}
}

// parseEvents follows the rules of the HTML standard for text/event-stream.
func parseEvents(b []byte, at func(int) int64, p *page) {
	b, pos := bytes.TrimPrefix(b, []byte("\xef\xbb\xbf")), 0
	var m Message
	var data []byte
	filled := false
	for pos < len(b) {
		n := bytes.IndexAny(b[pos:], "\r\n")
		if n < 0 {
			break // the rest has not arrived yet
		}
		line, end := b[pos:pos+n], pos+n
		pos = end + 1
		if b[end] == '\r' && pos < len(b) && b[pos] == '\n' {
			pos++
		}
		if len(line) == 0 {
			if filled {
				m.At = at(end)
				p.add(m, bytes.TrimSuffix(data, []byte("\n")))
			}
			m, data, filled = Message{}, nil, false
			continue
		}
		name, value, _ := bytes.Cut(line, []byte(":"))
		value = bytes.TrimPrefix(value, []byte(" "))
		switch string(name) {
		case "data":
			data, filled = append(append(data, value...), '\n'), true
		case "event":
			m.Event, filled = string(value), true
		case "id":
			m.ID, filled = string(value), true
		}
	}
}

func (e *Engine) webSocket(rec *capture.Record, p *page) error {
	up, err1 := e.load(&rec.Req)
	down, err2 := e.load(&rec.Resp)
	if err := errors.Join(err1, err2); err != nil {
		return err
	}
	sides := [2]*side{
		{rest: down, joiner: capture.NewJoiner(rec.RespHeader, false)},
		{rest: up, joiner: capture.NewJoiner(rec.RespHeader, true)},
	}
	calls := capture.NewCalls(rec.RespHeader)
	for _, f := range rec.Frames {
		s := sides[0]
		if f.Client {
			s = sides[1]
		}
		n := min(f.Len, int64(len(s.rest)))
		part := s.rest[:n]
		s.rest = s.rest[n:]
		if n < f.Len {
			s.joiner.Cut() // the storage limit was reached
		}
		if f.Op >= 8 { // control frames may come between the parts of a message
			p.add(Message{At: f.At, Client: f.Client, Op: f.Op}, part)
			continue
		}
		s.joiner.Begin(f)
		s.joiner.Write(part)
		data, ok := s.joiner.End(f)
		if !ok {
			continue
		}
		first := s.joiner.First
		m := Message{At: first.At, Client: first.Client, Op: first.Op}
		// What the client starts gives the later messages their names.
		if calls != nil && !p.whole && m.Op == 1 && (m.Client || p.wants()) {
			m.Call = calls.Read(m.Client, data)
		}
		p.add(m, data)
	}
	return nil
}

// side is one direction of a WebSocket.
type side struct {
	rest   []byte // payloads not yet given to a frame
	joiner *capture.Joiner
}
