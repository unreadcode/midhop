package capture

import (
	"bytes"
	"compress/flate"
	"fmt"
	"io"
	"strings"
	"testing"
	"time"
)

func TestOperationInForm(t *testing.T) {
	const typ = `multipart/form-data; boundary="b 1"`
	part := func(name, body string) string {
		return "--b 1\r\nContent-Disposition: form-data; name=\"" + name + "\"\r\n\r\n" + body + "\r\n"
	}
	operation := part("operations", `{"query":"mutation Add($f: Upload!) { add(file: $f) }","variables":{"f":null}}`)
	for body, want := range map[string]string{
		operation + part("map", `{"0":["variables.f"]}`) + part("0", "\x00\xff") + "--b 1--\r\n":      "mutation Add",
		part("operations", `[{"query":"mutation A { a }"},{"query":"mutation B { b }"}]`) + "--b 1--": "mutation A, mutation B",
		part("map", "{}") + operation + "--b 1--":                                                     "mutation Add",
		operation[:len(operation)-20]:                                                                 "mutation Add", // cut off
		part("operations", "not JSON") + "--b 1--":                                                    "",
		part("name", `{"query":"mutation A { a }"}`) + "--b 1--":                                      "",
		"--b 1\r\nContent-Disposition: form-data; name=":                                              "",
		"--b 1": "", "": "",
	} {
		if got := operationInForm(typ, []byte(body)); got != want {
			t.Errorf("%q: %q, want %q", body, got, want)
		}
	}
	for _, typ := range []string{"multipart/form-data", "multipart/form-data; boundary=", "multipart/form-data; boundary=other", "multipart/;"} {
		if got := operationInForm(typ, []byte(operation)); got != "" {
			t.Errorf("%s: %q", typ, got)
		}
	}

	s, err := Open(t.TempDir(), DefaultLimits)
	if err != nil {
		t.Fatal(err)
	}
	tx := s.Begin("http", "", "POST", "https://a.test/graphql")
	tx.Edit(func(r *Record) {
		r.ReqHeader = "POST / HTTP/1.1\r\nContent-Type: " + typ + "\r\n\r\n"
	})
	tx.ReqBody().Write([]byte(operation[:30]))
	tx.ReqBody().Write([]byte(operation[30:] + part("0", strings.Repeat("x", 100<<10))))
	// The name is there before the upload has ended.
	for end := time.Now().Add(5 * time.Second); tx.summary().Op != "mutation Add"; time.Sleep(time.Millisecond) {
		if time.Now().After(end) {
			t.Fatalf("%q", tx.summary().Op)
		}
	}
	tx.RespBody().Write([]byte(`{"errors":[{"message":"too big"}],"data":null}`))
	tx.End(nil)
	s.Close()
	if page, _ := s.List(Filter{}, 0, 1); page[0].FaultText != "too big" {
		t.Errorf("%+v", page[0])
	}
}

func TestCalls(t *testing.T) {
	c := NewCalls("HTTP/1.1 101 X\r\nsec-websocket-protocol: graphql-transport-ws\r\n\r\n")
	for i, m := range []struct {
		client bool
		body   string
		want   string
	}{
		{true, `{"type":"connection_init","payload":{"query":"query No { a }"}}`, "connection_init||"},
		{false, `{"type":"connection_ack"}`, "connection_ack||"},
		{true, `{"id":"a","type":"subscribe","payload":{"query":"subscription On { m }"}}`, "subscribe|a|subscription On"},
		{true, `{"payload":{"variables":{"type":"x"},"query":"{ me }"},"type":"start","id":2}`, "start|2|query { me }"},
		{false, `{"id":"a","type":"next","payload":{"data":{"m":1}}}`, "next|a|subscription On"},
		{false, `{"payload":{"data":{"m":1},"errors":[{"message":"x"}]},"id":"a","type":"next"}`, "next|a|subscription On|partly 1 x"},
		{false, `{"id":2,"type":"data","payload":{"errors":[{"message":"x"},{"message":"y"}],"data":null}}`, "data|2|query { me }|2 x y"},
		{false, `{"id":"a","type":"error","payload":[{"message":"x","path":["m"]},{"message":"y"}]}`, "error|a|subscription On|2 x y"},
		{false, `{"id":"2","type":"error","payload":{"message":"old"}}`, "error|2|query { me }|1 old"},
		{false, `{"type":"connection_error","payload":{"message":"no"}}`, "connection_error|||1 no"},
		{false, `{"id":"a","type":"error"}`, "error|a|subscription On|1 "},
		{false, `{"id":"a","type":"error","payload":[]}`, "error|a|subscription On|1 "},
		{false, `{"id":"b","type":"complete"}`, "complete|b|"},
		{true, `{"id":"a","type":"complete"}`, "complete|a|subscription On"},
		// An ID may be used again.
		{true, `{"id":"a","type":"subscribe","payload":{"query":"nothing"}}`, "subscribe|a|"},
		// A server cannot start anything.
		{false, `{"id":"s","type":"start","payload":{"query":"{ a }"}}`, "start|s|"},
		// cut off
		{true, `{"id":"c","type":"subscribe","payload":{"operationName":"Long","query":"query Long { a`, "subscribe|c|Long"},
		{false, `{"id":"c","type":"next","payload":{"errors":[{"message":"x"}],"data":{"a`, "next|c|Long|1 x"},
		// something else
		{true, `{"id":"a"}`, ""}, {true, `{"type":7}`, ""}, {true, `{"type":"subscribe","payload":"x"}`, "subscribe||"},
		{true, `[]`, ""}, {true, `{`, ""}, {true, ``, ""}, {true, "\xff\x00", ""}, {true, `ping`, ""}, {true, `{"type"`, ""},
	} {
		got := ""
		if r := c.Read(m.client, []byte(m.body)); r != nil {
			got = r.Type + "|" + r.ID + "|" + r.Name
			if f := r.Fault; f != nil {
				got += "|"
				if f.Partial {
					got += "partly "
				}
				got += fmt.Sprint(f.Count)
				for _, e := range f.Errors {
					got += " " + e.Message
				}
			}
		}
		if got != m.want {
			t.Errorf("%d %s\ngot  %s\nwant %s", i, m.body, got, m.want)
		}
	}
	long := strings.Repeat("ä", 1000)
	if r := c.Read(false, []byte(`{"id":"`+long+`","type":"`+long+`"}`)); len(r.ID) > callIDLimit+3 || len(r.Type) > callIDLimit+3 {
		t.Error(len(r.ID), len(r.Type))
	}
	for _, header := range []string{"", "Sec-WebSocket-Protocol: chat", "Sec-WebSocket-Protocol: mqtt, graphql-ws", "X: graphql-ws"} {
		if NewCalls("HTTP/1.1 101 X\r\n"+header+"\r\n\r\n") != nil {
			t.Errorf("%q", header)
		}
	}
}

func TestLongIDsAreNotKept(t *testing.T) {
	c := NewCalls("\nSec-WebSocket-Protocol: graphql-ws")
	long := strings.Repeat("x", 60<<10)
	for _, name := range []string{"A", "B"} {
		m := c.Read(true, []byte(start(long+name, name)))
		if m == nil || m.Name != "subscription "+name || len(m.ID) > callIDLimit+3 {
			t.Errorf("%+v", m)
		}
	}
	if m := c.Read(false, []byte(`{"id":"`+long+`A","type":"next"}`)); m == nil || m.Name != "" {
		t.Errorf("%+v", m)
	}
	kept := 0
	for id := range c.names {
		kept += len(id)
	}
	if kept > 1<<10 {
		t.Errorf("keeps %d bytes of two IDs", kept)
	}
}

func FuzzCalls(f *testing.F) {
	f.Add(true, `{"id":"a","type":"subscribe","payload":{"query":"subscription On { m }"}}`)
	f.Add(false, `{"id":1,"type":"error","payload":[{"message":"x"},7]}`)
	f.Add(false, `{"payload":[[{}]],"payload":{"errors":[null]},"type":"data"}`)
	f.Fuzz(func(_ *testing.T, client bool, s string) {
		c := NewCalls("\nSec-WebSocket-Protocol: graphql-ws")
		c.Read(client, []byte(s))
		c.Read(!client, []byte(s))
		operationInForm("multipart/form-data; boundary=a", []byte(s))
	})
}

// webSocket records frames the way the proxy does.
type webSocket struct{ *Tx }

func newWebSocket(s *Store, protocol, extensions string) webSocket {
	tx := s.Begin("http", "", "GET", "https://a.test/graphql")
	tx.Edit(func(r *Record) {
		r.RespHeader = "HTTP/1.1 101 Switching Protocols\r\nSec-WebSocket-Protocol: " + protocol +
			"\r\nSec-WebSocket-Extensions: " + extensions + "\r\n\r\n"
		r.Kind = "websocket"
	})
	return webSocket{tx}
}

func (w webSocket) frame(client bool, op, rsv byte, fin bool, pieces ...string) {
	n := 0
	for _, p := range pieces {
		n += len(p)
	}
	w.AddFrame(Frame{Client: client, Op: op, RSV: rsv, Fin: fin, Len: int64(n)})
	for _, p := range pieces {
		if client {
			w.ReqBody().Write([]byte(p))
		} else {
			w.RespBody().Write([]byte(p))
		}
	}
}

// packed compresses messages, each with the memory of the ones before.
func packed(msgs ...string) (out []string) {
	var b bytes.Buffer
	w, _ := flate.NewWriter(&b, 9)
	for _, m := range msgs {
		b.Reset()
		io.WriteString(w, m)
		w.Flush()
		out = append(out, strings.TrimSuffix(b.String(), "\x00\x00\xff\xff"))
	}
	return out
}

func start(id, name string) string {
	return `{"id":"` + id + `","type":"subscribe","payload":{"query":"subscription ` + name + ` { a }"}}`
}

func TestOperationsOfWebSocket(t *testing.T) {
	s, err := Open(t.TempDir(), DefaultLimits)
	if err != nil {
		t.Fatal(err)
	}
	const deflate, plain = "permessage-deflate", ""
	var want []string
	socket := func(op, protocol, extensions string) webSocket {
		want = append(want, op)
		return newWebSocket(s, protocol, extensions)
	}

	w := socket("subscription A, subscription B", "graphql-transport-ws", plain)
	a, b := start("1", "A"), start("2", "B")
	w.frame(true, 1, 0, true, `{"type":"connection_init"}`)
	w.frame(false, 1, 0, true, start("9", "Server"))
	w.frame(true, 1, 0, false, a[:3], a[3:40])
	w.frame(true, 9, 0, true, "ping")
	w.frame(true, 9, 0, true)
	w.frame(true, 0, 0, false, a[40:])
	w.frame(true, 0, 0, true) // the end may be a frame without content
	w.frame(true, 2, 0, true, "\x00\xff")
	w.frame(true, 1, 0, true, b)
	w.frame(true, 1, 0, true, a)
	w.End(nil)

	w = socket("subscription Old", "graphql-ws", plain)
	w.frame(true, 1, 0, true, strings.Replace(start("1", "Old"), "subscribe", "start", 1))
	w.frame(true, 1, 0, true, `{"id":"1","type":"stop"}`)
	w.End(nil)

	p := packed(a, b, start("3", "C"))
	w = socket("subscription A, subscription B, subscription C", "graphql-transport-ws", deflate)
	w.frame(true, 1, 4, false, p[0][:5], p[0][5:9])
	w.frame(true, 0, 0, true, p[0][9:])
	w.frame(true, 1, 4, true, p[1])
	w.frame(true, 1, 4, true, p[2])
	w.End(nil)

	w = socket("subscription A, subscription B", "graphql-transport-ws", deflate+"; client_no_context_takeover")
	w.frame(true, 1, 4, true, packed(a)[0])
	w.frame(true, 1, 4, true, packed(b)[0])
	w.End(nil)

	// What cannot be unpacked ends the search, because the rest refers to it.
	w = socket("subscription A", "graphql-transport-ws", deflate)
	w.frame(true, 1, 4, true, p[0])
	w.frame(true, 1, 4, true, "\xff\xff\xff")
	w.frame(true, 1, 0, true, b)
	w.End(nil)

	// Little data can stand for a lot.
	w = socket("subscription A", "graphql-transport-ws", deflate)
	w.frame(true, 1, 4, true, p[0])
	w.frame(true, 1, 4, true, packed(strings.Repeat("x", 20<<20))[0])
	w.frame(true, 1, 0, true, b)
	w.End(nil)

	// A long message without compression is read as far as it matters.
	w = socket("subscription Long, subscription B", "graphql-transport-ws", plain)
	w.frame(true, 1, 0, true, strings.TrimSuffix(start("1", "Long"), "}}"), `,"variables":{"a":"`, strings.Repeat("x", 1<<20), `"}}}`)
	w.frame(true, 1, 0, true, b)
	w.End(nil)

	// A frame that never ends, and one without its start.
	w = socket("", "graphql-transport-ws", plain)
	w.AddFrame(Frame{Client: true, Op: 1, Fin: true, Len: 1<<63 - 1})
	w.ReqBody().Write([]byte(a))
	w.End(nil)
	w = socket("", "graphql-transport-ws", plain)
	w.frame(true, 0, 0, true, a)
	w.ReqBody().Write([]byte("no frame"))
	w.End(nil)

	w = socket("", "chat", plain) // nothing is guessed
	w.frame(true, 1, 0, true, a)
	w.End(nil)

	w = socket("many", "graphql-transport-ws", plain)
	for i := range 100 {
		w.frame(true, 1, 0, true, start("1", fmt.Sprint("Number", i)))
	}
	w.End(nil)

	s.Close()
	again, err := Reopen(s.Dir, DefaultLimits)
	if err != nil {
		t.Fatal(err)
	}
	defer again.Close()
	page, _ := again.List(Filter{}, 0, 50)
	if len(page) != len(want) {
		t.Fatal(len(page))
	}
	for i, r := range page {
		if want[i] == "many" {
			if len(r.Op) > opLimit+3 || !strings.HasPrefix(r.Op, "subscription Number0, subscription Number1, ") || !strings.HasSuffix(r.Op, "…") {
				t.Errorf("%q", r.Op)
			}
		} else if r.Op != want[i] {
			t.Errorf("%d: %q, want %q", i+1, r.Op, want[i])
		}
	}
	if got := find(t, again, "operation is subscription Old"); got != "2" {
		t.Errorf("found %q", got)
	}
}

// A socket lives long, so its operations are told while it is open.
func TestOperationsOfOpenWebSocket(t *testing.T) {
	s, err := Open(t.TempDir(), DefaultLimits)
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	w := newWebSocket(s, "graphql-transport-ws", "")
	wait := func(want string) {
		t.Helper()
		for end := time.Now().Add(5 * time.Second); w.summary().Op != want; time.Sleep(time.Millisecond) {
			if time.Now().After(end) {
				t.Fatalf("%q, want %q", w.summary().Op, want)
			}
		}
	}
	w.frame(true, 1, 0, true, start("1", "A"))
	wait("subscription A")
	// The answer shows that the empty frame at the end has passed.
	w.frame(true, 1, 0, false, start("2", "B"))
	w.frame(true, 0, 0, true)
	w.frame(false, 1, 0, true, `{"id":"2","type":"next"}`)
	wait("subscription A, subscription B")
	w.End(nil)
}

func FuzzOperationsOfWebSocket(f *testing.F) {
	f.Add([]byte("\x81\x05hello"), true)
	f.Add([]byte("\x01\x02{}\x80\x00\xc1\x03abc"), true)
	s, err := Open(f.TempDir(), DefaultLimits)
	if err != nil {
		f.Fatal(err)
	}
	f.Cleanup(func() { s.Close() })
	f.Fuzz(func(_ *testing.T, b []byte, pack bool) {
		w := newWebSocket(s, "graphql-ws", map[bool]string{true: "permessage-deflate"}[pack])
		n := w.newStarts()
		for len(b) > 1 {
			size := int(b[1])
			part := b[2:min(2+size, len(b))]
			w.AddFrame(Frame{Client: true, Fin: b[0]&0x80 != 0, RSV: b[0] >> 4 & 7, Op: b[0] & 15, Len: int64(size)})
			b = b[2+len(part):]
			if !n.read(w.Tx, part[:len(part)/2]) || !n.read(w.Tx, part[len(part)/2:]) {
				break
			}
		}
		w.End(nil)
	})
}
