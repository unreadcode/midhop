package control

import (
	"bytes"
	"compress/flate"
	"errors"
	"io"
	"net/http"
	"strings"

	"tapira/internal/capture"
	"tapira/internal/content"
)

const (
	maxShown    = 64 << 10  // bytes of one message in a list
	maxInflated = 16 << 20  // bytes one compressed message may grow to
	maxTotal    = 256 << 20 // bytes all of one side may grow to; reading them takes time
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

func (p *page) add(m Message, data []byte) {
	if p.total >= p.from && int64(len(p.list)) < p.limit {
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
	ext := capture.HeaderValue(rec.RespHeader, "Sec-WebSocket-Extensions")
	sides := [2]*side{{rest: down}, {rest: up}}
	if strings.Contains(ext, "permessage-deflate") {
		sides[0].inflate, sides[1].inflate = &inflater{}, &inflater{}
		sides[0].inflate.forget = strings.Contains(ext, "server_no_context_takeover")
		sides[1].inflate.forget = strings.Contains(ext, "client_no_context_takeover")
	}
	for _, f := range rec.Frames {
		s := sides[0]
		if f.Client {
			s = sides[1]
		}
		n := min(f.Len, int64(len(s.rest)))
		part := s.rest[:n]
		s.rest = s.rest[n:]
		s.cut = s.cut || n < f.Len
		if f.Op >= 8 { // control frames may come between the parts of a message
			p.add(Message{At: f.At, Client: f.Client, Op: f.Op}, part)
			continue
		}
		if f.Op != 0 {
			s.open, s.data, s.packed = Message{At: f.At, Client: f.Client, Op: f.Op}, nil, f.RSV&4 != 0
		}
		s.data = append(s.data, part...)
		if !f.Fin {
			continue
		}
		if s.packed && s.inflate != nil && !s.cut {
			s.data = s.inflate.message(s.data)
		}
		p.add(s.open, s.data)
	}
	return nil
}

// side is one direction of a WebSocket.
type side struct {
	rest    []byte // payloads not yet given to a frame
	cut     bool   // the storage limit was reached
	open    Message
	data    []byte
	packed  bool
	inflate *inflater
}

// inflater undoes permessage-deflate (RFC 7692). Messages may refer back to
// the ones before them.
type inflater struct {
	forget bool
	window []byte
	total  int
	broken bool
}

func (z *inflater) message(b []byte) []byte {
	if z.broken {
		return b
	}
	// The sender leaves out the end of the block; the second block ends the
	// stream for the reader.
	src := io.MultiReader(bytes.NewReader(b), strings.NewReader("\x00\x00\xff\xff\x01\x00\x00\xff\xff"))
	out, err := io.ReadAll(io.LimitReader(flate.NewReaderDict(src, z.window), maxInflated+1))
	if z.total += len(out); err != nil || len(out) > maxInflated || z.total > maxTotal {
		z.broken = true // what follows may depend on this
		return b
	}
	if !z.forget {
		z.window = append(z.window, out...)
		z.window = bytes.Clone(z.window[max(0, len(z.window)-32<<10):])
	}
	return out
}
