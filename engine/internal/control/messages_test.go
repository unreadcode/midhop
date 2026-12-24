package control

import (
	"bytes"
	"compress/flate"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/andybalholm/brotli"
	"github.com/klauspost/compress/zstd"

	"midhop/internal/capture"
	"midhop/internal/rules"
)

func messages(t *testing.T, url string) (total int, out []Message) {
	t.Helper()
	b, _ := get(t, url)
	var v struct {
		Total    int
		Messages []Message
	}
	if err := json.Unmarshal([]byte(b), &v); err != nil {
		t.Fatal(err, b)
	}
	return v.Total, v.Messages
}

func TestEventStream(t *testing.T) {
	s, srv := newAPI(t)
	head := "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n\r\n"
	tx := add(s, "GET", "https://a.test/", head, ": hi\n\nevent: add\nid: 7\ndata: a\ndata:b\r\n\r\nda", 200)
	time.Sleep(30 * time.Millisecond)
	_, _ = tx.RespBody().Write([]byte("ta: second\n\ndata: unfinished\n"))
	tx.End(nil)
	url := srv.URL + "/records/1/messages"
	eventually(t, func() bool { n, _ := messages(t, url); return n == 2 })
	_, ms := messages(t, url)
	if m := ms[0]; m.Event != "add" || m.ID != "7" || string(m.Data) != "a\nb" || m.At > 25000 {
		t.Errorf("%+v", m)
	}
	if m := ms[1]; string(m.Data) != "second" || m.At < 30000 {
		t.Errorf("%+v", m)
	}
	if n, ms := messages(t, url+"?offset=1&limit=1"); n != 2 || len(ms) != 1 || string(ms[0].Data) != "second" {
		t.Error(n, ms)
	}
	if n, ms := messages(t, url+"?offset=9"); n != 2 || len(ms) != 0 {
		t.Error(n, ms)
	}
}

// deflated packs messages the way a browser does, each with the memory of the
// ones before.
func deflated(msgs ...string) (out [][]byte) {
	var b bytes.Buffer
	w, _ := flate.NewWriter(&b, 9)
	for _, m := range msgs {
		b.Reset()
		_, _ = io.WriteString(w, m)
		_ = w.Flush()
		out = append(out, bytes.Clone(bytes.TrimSuffix(b.Bytes(), []byte("\x00\x00\xff\xff"))))
	}
	return out
}

func TestWebSocketMessages(t *testing.T) {
	s, srv := newAPI(t)
	long := strings.Repeat("a long message ", 20)
	packed := deflated(long, long+"again")
	tx := s.Begin("websocket", "c", "GET", "https://a.test/ws")
	tx.Edit(func(r *capture.Record) {
		r.RespHeader = "HTTP/1.1 101 Switching Protocols\r\nSec-WebSocket-Extensions: permessage-deflate\r\n\r\n"
	})
	frame := func(client, fin bool, op, rsv byte, p []byte) {
		tx.AddFrame(capture.Frame{Client: client, Fin: fin, Op: op, RSV: rsv, Len: int64(len(p))})
		if client {
			_, _ = tx.ReqBody().Write(p)
		} else {
			_, _ = tx.RespBody().Write(p)
		}
	}
	frame(true, true, 1, 0, []byte("hello"))
	frame(false, false, 1, 4, packed[0][:5])
	frame(false, true, 9, 0, []byte("ping"))
	frame(false, true, 0, 0, packed[0][5:])
	frame(false, true, 1, 4, packed[1])
	tx.End(nil)
	eventually(t, func() bool { b, _ := get(t, srv.URL+"/records/1"); return strings.Contains(b, `"done":true`) })
	var got []string
	eventually(t, func() bool {
		got = nil
		_, ms := messages(t, srv.URL+"/records/1/messages")
		for _, m := range ms {
			got = append(got, fmt.Sprintf("%v %d %s", m.Client, m.Op, m.Data))
		}
		return len(got) == 4 && strings.HasSuffix(got[3], "again")
	})
	want := []string{"true 1 hello", "false 9 ping", "false 1 " + long, "false 1 " + long + "again"}
	if strings.Join(got, "|") != strings.Join(want, "|") {
		t.Errorf("%q", got)
	}
}

// Each message of GraphQL tells what it is about, also when the one that named
// the operation is on another page.
func TestMessagesOfGraphQL(t *testing.T) {
	s, srv := newAPI(t)
	for _, protocol := range []string{"graphql-transport-ws", "chat"} {
		tx := s.Begin("websocket", "c", "GET", "https://a.test/ws")
		tx.Edit(func(r *capture.Record) {
			r.RespHeader = "HTTP/1.1 101 X\r\nSec-WebSocket-Extensions: permessage-deflate\r\nSec-WebSocket-Protocol: " + protocol + "\r\n\r\n"
		})
		frame := func(client, fin bool, op, rsv byte, p []byte) {
			tx.AddFrame(capture.Frame{Client: client, Fin: fin, Op: op, RSV: rsv, Len: int64(len(p))})
			if client {
				_, _ = tx.ReqBody().Write(p)
			} else {
				_, _ = tx.RespBody().Write(p)
			}
		}
		up := deflated(`{"id":"1","type":"subscribe","payload":{"query":"subscription On { m }"}}`)[0]
		// The errors come after more than a page shows of the message.
		down := deflated(`{"id":"1","type":"next","payload":{"data":{"m":"`+strings.Repeat("x", 2*maxShown)+`"},"errors":[{"message":"late"}]}}`,
			`{"id":"1","type":"complete"}`)
		frame(true, false, 1, 4, up[:9])
		frame(true, true, 0, 0, up[9:])
		frame(false, false, 1, 4, down[0][:9])
		frame(false, true, 9, 0, nil)
		frame(false, true, 0, 0, down[0][9:])
		frame(false, true, 1, 4, down[1])
		tx.End(nil)
	}
	calls := func(url string) string {
		var got []string
		_, ms := messages(t, srv.URL+url)
		for _, m := range ms {
			c := "-"
			if m.Call != nil {
				if c = m.Call.Type + " " + m.Call.ID + " " + m.Call.Name; m.Call.Fault != nil {
					c += " " + m.Call.Fault.Errors[0].Message
				}
			}
			got = append(got, c)
		}
		return strings.Join(got, "|")
	}
	eventually(t, func() bool { b, _ := get(t, srv.URL+"/records/2"); return strings.Contains(b, `"done":true`) })
	want := "subscribe 1 subscription On|-|next 1 subscription On late|complete 1 subscription On"
	eventually(t, func() bool { return calls("/records/1/messages") == want })
	if got := calls("/records/1/messages?offset=3&limit=1"); got != "complete 1 subscription On" {
		t.Error(got)
	}
	if got := calls("/records/2/messages"); got != "-|-|-|-" {
		t.Error(got)
	}
	if b, _ := get(t, srv.URL+"/records?limit=5"); strings.Count(b, `"op":"subscription On"`) != 1 {
		t.Error(b)
	}
}

// Little data can stand for a lot. Only the page asked for may stay in memory.
func TestInflatedMessagesAreNotKept(t *testing.T) {
	s, srv := newAPI(t)
	tx := s.Begin("websocket", "c", "GET", "https://a.test/ws")
	tx.Edit(func(r *capture.Record) {
		r.RespHeader = "HTTP/1.1 101 Switching Protocols\r\nSec-WebSocket-Extensions: permessage-deflate; server_no_context_takeover\r\n\r\n"
	})
	packed := deflated(strings.Repeat("x", 1<<20))[0]
	for range 30 {
		tx.AddFrame(capture.Frame{Fin: true, Op: 1, RSV: 4, Len: int64(len(packed))})
		_, _ = tx.RespBody().Write(packed)
	}
	tx.End(nil)
	eventually(t, func() bool { b, _ := get(t, srv.URL+"/records/1"); return strings.Contains(b, `"done":true`) })
	eventually(t, func() bool { // until the body has reached the disk
		total, ms := messages(t, srv.URL+"/records/1/messages?offset=28&limit=5")
		return total == 30 && len(ms) == 2 && ms[1].Size == 1<<20 && len(ms[1].Data) == maxShown
	})
	p := &page{from: 0, limit: 2}
	for range 5 {
		p.add(Message{}, make([]byte, 1<<20))
	}
	if p.total != 5 || len(p.list) != 2 || cap(p.list[0].Data) > 2*maxShown {
		t.Errorf("%d kept, %d bytes each", len(p.list), cap(p.list[0].Data))
	}
}

func TestModernEncodings(t *testing.T) {
	s, srv := newAPI(t)
	text := strings.Repeat("hello ", 1000)
	var br, zs bytes.Buffer
	bw := brotli.NewWriter(&br)
	_, _ = io.WriteString(bw, text)
	bw.Close()
	zw, _ := zstd.NewWriter(&zs)
	_, _ = io.WriteString(zw, text)
	zw.Close()
	for _, c := range [][2]string{{"br", br.String()}, {"zstd", zs.String()}, {"br", "\xff\xffnot brotli"}, {"zstd", "not zstd"}} {
		add(s, "GET", "https://a.test/", "HTTP/1.1 200 OK\r\nContent-Encoding: "+c[0]+"\r\n\r\n", c[1], 200).End(nil)
	}
	eventually(t, func() bool { b, _ := get(t, srv.URL+"/records/4/response"); return b != "" })
	for id, want := range map[int]string{1: text, 2: text, 3: "\xff\xffnot brotli", 4: "not zstd"} {
		b, resp := get(t, fmt.Sprintf("%s/records/%d/response?decode=1", srv.URL, id))
		if b != want || (resp.Header.Get("X-Encoding") == "") != (id < 3) {
			t.Errorf("%d: %d bytes, %v", id, len(b), resp.Header)
		}
	}
}

func TestHAR(t *testing.T) {
	s, srv := newAPI(t)
	tx := add(s, "POST", "https://a.test/p?q=a+b&x", "HTTP/1.1 201 Created\r\nContent-Type: text/plain\r\n\r\n", "ok", 201)
	tx.Edit(func(r *capture.Record) {
		r.ReqHeader = ":method: POST\r\nX-A: 1:2\r\n"
	})
	_, _ = tx.ReqBody().Write([]byte{0xff, 0})
	tx.End(nil)
	add(s, "GET", "https://b.test/", "", "", 200).End(nil)
	eventually(t, func() bool { b, _ := get(t, srv.URL+"/records/2"); return strings.Contains(b, `"done":true`) })
	eventually(t, func() bool { // until the bodies have reached the disk
		req, _ := get(t, srv.URL+"/records/1/request")
		resp, _ := get(t, srv.URL+"/records/1/response")
		return len(req) == 2 && resp == "ok"
	})
	b, _ := get(t, srv.URL+"/har?host=a.test")
	var v struct{ Log struct{ Entries []harEntry } }
	if err := json.Unmarshal([]byte(b), &v); err != nil {
		t.Fatal(err, b)
	}
	if len(v.Log.Entries) != 1 {
		t.Fatal(b)
	}
	h := v.Log.Entries[0]
	if h.Response.Content.Text != "ok" || *h.Response.Status != 201 || h.Request.PostData.Encoding != "base64" ||
		fmt.Sprint(*h.Request.QueryString) != "[{q a b} {x }]" || fmt.Sprint(h.Request.Headers) != "[{:method POST} {X-A 1:2}]" {
		t.Error(b)
	}
}

func TestRulesAPI(t *testing.T) {
	s, _ := newAPI(t)
	e := &Engine{Store: s, Rules: new(rules.Set)}
	srv := newServer(t, e)
	put := func(body string) int {
		req, _ := http.NewRequest("PUT", srv+"/rules", strings.NewReader(body))
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		resp.Body.Close()
		return resp.StatusCode
	}
	if b, _ := get(t, srv+"/rules"); strings.TrimSpace(b) != `{"rules":[]}` {
		t.Error(b)
	}
	file, _ := json.Marshal(filepath.Join(t.TempDir(), "x"))
	if c := put(`{"rules":[{"name":"a","on":true,"kind":"map_local","url":"*","file":` + string(file) + `}]}`); c != 200 || len(e.Rules.All()) != 1 {
		t.Error(c)
	}
	if c := put(`{"rules":[{"kind":"map_local","url":""}]}`); c != 400 || len(e.Rules.All()) != 1 {
		t.Error("a bad list was taken over:", c)
	}
}
