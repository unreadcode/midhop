package capture

import (
	"bytes"
	"encoding/json"
	"slices"
	"strings"
)

// GraphQL runs many operations over one WebSocket. There are two protocols for
// it, which differ in the names of their messages. The handshake tells whether
// one of them is spoken, so no other WebSocket is guessed at.

const (
	startLimit  = 256 << 10 // how long a message of the client may be, as it was sent, to be read behind the traffic
	startEach   = 1 << 20   // what it may grow to without its compression
	startTotal  = 32 << 20  // and all of them together
	callIDLimit = 100
)

// SocketCall is what a message of GraphQL over a WebSocket is about.
type SocketCall struct {
	Type  string `json:"type"`
	ID    string `json:"id,omitempty"`    // of the operation
	Name  string `json:"name,omitempty"`  // of the operation, such as "subscription OnMessage"
	Fault *Fault `json:"fault,omitempty"` // the errors it reports
}

// Calls reads the messages of a WebSocket one after the other. It knows which
// operation an ID stands for, which only the first message about it tells.
type Calls struct{ names map[string]string }

// NewCalls returns nil if the header of the response does not say that the
// WebSocket is for GraphQL.
func NewCalls(header string) *Calls {
	switch HeaderValue(header, "Sec-WebSocket-Protocol") {
	case "graphql-transport-ws", "graphql-ws":
		return &Calls{names: map[string]string{}}
	}
	return nil
}

// Read returns nil if the message is not one of the protocol. Its end may be
// missing.
func (c *Calls) Read(client bool, data []byte) *SocketCall {
	most := faultLimit
	if client {
		most = headLimit
	}
	m, payload := readEnvelope(data[:min(len(data), most)])
	if m == nil {
		return nil
	}
	switch m.Type {
	case "subscribe", "start":
		if !client {
			break
		}
		m.Name = shorten(operationsIn(payload))
		if len(m.ID) <= callIDLimit { // longer ones could fill the memory
			c.names[m.ID] = m.Name
		}
	case "next", "data":
		if !client {
			m.Fault = faultIn(bytes.NewReader(payload))
		}
	case "error", "connection_error":
		if !client {
			m.Fault = refusal(payload)
		}
	}
	if m.Name == "" && m.ID != "" {
		m.Name = c.names[m.ID]
	}
	m.ID = clip(m.ID, callIDLimit)
	return m
}

// readEnvelope returns what is around the payload, and all from where that
// begins. The type may come after it.
func readEnvelope(data []byte) (m *SocketCall, payload []byte) {
	d := json.NewDecoder(bytes.NewReader(data))
	d.UseNumber()
	if first, err := d.Token(); err != nil || first != json.Delim('{') {
		return nil, nil
	}
	m = &SocketCall{}
	for {
		key, err := d.Token()
		if err != nil || key == json.Delim('}') {
			break
		}
		value, err := d.Token()
		if err != nil {
			break
		}
		switch key {
		case "type":
			m.Type, _ = value.(string)
		case "id":
			switch id := value.(type) {
			case string:
				m.ID = id
			case json.Number:
				m.ID = id.String()
			}
		case "payload":
			payload = nil
			if _, ok := value.(json.Delim); ok {
				payload = data[d.InputOffset()-1:]
			}
		}
		if !skipRest(d, value) {
			break
		}
	}
	if m.Type == "" {
		return nil, nil
	}
	m.Type = clip(m.Type, callIDLimit)
	return m, payload
}

// refusal reads the errors of an operation that ended with them: a list, or a
// single one in the older protocol.
func refusal(payload []byte) *Fault {
	f := &Fault{Errors: []FaultError{}}
	d := json.NewDecoder(bytes.NewReader(payload))
	if bytes.HasPrefix(payload, []byte("[")) {
		_, _ = d.Token()
		for d.More() {
			var raw json.RawMessage
			if d.Decode(&raw) != nil {
				break
			}
			f.add("GraphQL", graphQLError(raw))
		}
	} else {
		var raw json.RawMessage
		if d.Decode(&raw) == nil {
			f.add("GraphQL", graphQLError(raw))
		}
	}
	if f.Count == 0 { // it failed all the same
		f.add("GraphQL", FaultError{})
	}
	return f
}

func clip(s string, most int) string {
	if len(s) > most {
		return strings.ToValidUTF8(s[:most], "") + "…"
	}
	return s
}

func shorten(op string) string { return clip(op, opLimit) }

// starts finds the operations that a client starts over a WebSocket, while it
// is open. It belongs to the writer, which has the content of the frames one
// after the other, but in pieces of any size.
type starts struct {
	calls  *Calls
	joiner *Joiner
	next   int // the frame to look at
	frame  Frame
	inside bool
	left   int64 // of the content of frame
	ops    []string
}

// newStarts returns nil if the transaction is something else.
func (t *Tx) newStarts() *starts {
	t.mu.Lock()
	kind, header := t.r.Kind, t.r.RespHeader
	t.mu.Unlock()
	if kind != "websocket" {
		return nil
	}
	calls := NewCalls(header)
	if calls == nil {
		return nil
	}
	n := &starts{calls: calls, joiner: NewJoiner(header, true)}
	n.joiner.most = startLimit
	if z := n.joiner.inflate; z != nil {
		z.each, z.all = startEach, startTotal
	}
	return n
}

// follow goes on with the next piece of what the client sent, or only with
// frames that have no content.
func (t *Tx) follow(p []byte) {
	if t.starts != nil && !t.starts.read(t, p) {
		t.starts = nil
	}
}

// read returns false once no more can be learnt.
func (n *starts) read(t *Tx, p []byte) bool {
	for {
		if !n.inside {
			if !n.advance(t) {
				return len(p) == 0 // or there are more frames than are kept
			}
			if n.inside, n.left = true, n.frame.Len; n.frame.Op < 8 {
				n.joiner.Begin(n.frame)
			}
		}
		k := min(int64(len(p)), n.left)
		if n.frame.Op < 8 {
			n.joiner.Write(p[:k])
		}
		p, n.left = p[k:], n.left-k
		if n.left > 0 {
			return true
		}
		if n.inside = false; n.frame.Op >= 8 {
			continue
		}
		data, whole := n.joiner.End(n.frame)
		if z := n.joiner.inflate; z != nil && z.broken {
			return false
		}
		if whole && n.joiner.First.Op == 1 && !n.note(t, data) {
			return false
		}
	}
}

// advance goes to the next frame of the client.
func (n *starts) advance(t *Tx) bool {
	t.mu.Lock()
	defer t.mu.Unlock()
	for n.next < len(t.r.Frames) {
		n.frame = t.r.Frames[n.next]
		if n.next++; n.frame.Client {
			return true
		}
	}
	return false
}

// note adds the operation that a message starts to those of the record. It
// returns false when there is no room for more.
func (n *starts) note(t *Tx, data []byte) bool {
	c := n.calls.Read(true, data)
	clear(n.calls.names) // they are not asked for here
	if c == nil || c.Name == "" || slices.Contains(n.ops, c.Name) {
		return true
	}
	n.ops = append(n.ops, c.Name)
	op := strings.Join(n.ops, ", ")
	t.mu.Lock()
	t.r.Op = shorten(op)
	t.mu.Unlock()
	t.s.version.Add(1)
	return len(op) <= opLimit
}
