package capture

import (
	"bytes"
	"compress/gzip"
	"context"
	"encoding/base64"
	"encoding/binary"
	"io"
	"runtime"
	"strings"
	"testing"
	"time"
)

func frame(flags byte, content string) string {
	return string(binary.BigEndian.AppendUint32([]byte{flags}, uint32(len(content)))) + content
}

func zipped(s string) string {
	var b bytes.Buffer
	z := gzip.NewWriter(&b)
	_, _ = z.Write([]byte(s))
	_ = z.Close()
	return b.String()
}

type answered struct {
	name, ask, header, body string
	status                  int
	want                    *Call
}

func answers() []answered {
	const web, text = "Content-Type: application/grpc-web+proto", "Content-Type: application/grpc-web-text; charset=utf-8"
	const stream, ask = "Content-Type: application/connect+json", "Connect-Protocol-Version: 1"
	const gone = "grpc-status: 5\r\ngrpc-message: caf%C3%A9 gone\r\n"
	b64 := func(s string) string { return base64.StdEncoding.EncodeToString([]byte(s)) }
	message, end := frame(0, "\x08\x01"), frame(0x80, gone)
	fine, bad := &Call{}, &Call{5, "café gone"}
	large := frame(0, strings.Repeat("x", 100_000))
	failed := `{"error":{"code":"not_found","message":"café gone"},"metadata":{}}`
	return []answered{
		{"ok", "", web, message + frame(0x80, "grpc-status:0\r\n"), 200, fine},
		{"failed", "", web, message + end, 200, bad},
		{"json", "", "content-type: Application/gRPC-Web+JSON", end, 200, bad},
		{"behind large ones", "", web, large + message + large + large + end, 200, bad},
		{"stray percent sign", "", web, frame(0x80, "Grpc-Status:13\nGrpc-Message:100% wrong"), 200, &Call{13, "100% wrong"}},
		{"long message", "", web, frame(0x80, "grpc-status:2\r\ngrpc-message:"+strings.Repeat("x", 9000)), 200, &Call{2, strings.Repeat("x", faultText) + "…"}},
		{"compressed trailer", "", web + "\r\nGrpc-Encoding: gzip", message + frame(0x81, zipped(gone)), 200, bad},
		{"unknown compression", "", web, frame(0x81, zipped(gone)), 200, nil},
		{"compressed body", "", web + "\r\nContent-Encoding: gzip", zipped(large + end), 200, bad},
		{"text", "", text, b64(message + end), 200, bad},
		{"text in pieces", "", text, b64(message) + b64(large) + b64(end[:4]) + b64(end[4:]), 200, bad},
		{"text cut", "", text, b64(message + end)[:40], 200, nil},
		{"not base64", "", text, "****" + b64(end), 200, nil},
		{"status in the header", "", web + "\r\nGrpc-Status: 7", "x", 200, nil}, // see grpcStatus
		{"no trailer", "", web, message, 200, nil},
		{"trailer without a status", "", web, frame(0x80, "a: b\r\n"), 200, nil},
		{"trailer cut", "", web, message + end[:len(end)-1], 200, nil},
		{"length cut", "", web, message + end[:3], 200, nil},
		{"message of 4 GB", "", web, "\x00\xff\xff\xff\xff" + end, 200, nil},
		{"trailer of 4 GB", "", web, "\x80\xff\xff\xff\xff" + gone, 200, nil},
		{"unknown flags", "", web, frame(0x40, "") + end, 200, nil},
		{"error page", "", web, "<html>", 200, nil},
		{"other type", "", "Content-Type: application/proto", end, 200, nil},

		{"stream ok", ask, stream, frame(0, "{}") + frame(2, "{}"), 200, fine},
		{"stream failed", ask, stream, frame(0, "{}") + frame(2, failed), 200, bad},
		{"stream compressed", ask, stream + "\r\nConnect-Content-Encoding: gzip", frame(1, zipped("{}")) + frame(3, zipped(failed)), 200, bad},
		{"stream with an unknown code", ask, stream, frame(2, `{"error":{"code":7}}`), 200, &Call{Code: 2}},
		{"stream with odd errors", ask, stream, frame(2, `{"error":"x"}`), 200, &Call{Code: 2}},
		{"stream without error", ask, stream, frame(2, `{"error":null}`), 200, fine},
		{"stream cut", ask, stream, frame(0, "{}"), 200, nil},
		{"stream broken", ask, stream, frame(2, `{"error":`), 200, nil},

		{"unary failed", ask, "Content-Type: application/json", `{"code":"not_found","message":"café gone"}`, 404, bad},
		{"unary by its type", "Content-Type: application/proto", "Content-Type: application/json", `{"code":"not_found","message":"café gone"}`, 404, bad},
		{"unary with another error", ask, "Content-Type: application/json", `{"code":"E17"}`, 404, nil},
		{"unary ok", ask, "Content-Type: application/json", `{"code":"not_found"}`, 200, nil},
		{"some other API", "Accept: */*", "Content-Type: application/json", `{"code":"not_found"}`, 404, nil},
	}
}

func (a *answered) record() Record {
	return Record{Kind: "http", Method: "POST", URL: "https://a.test/x.Y/Z", Status: a.status,
		ReqHeader:  "POST / HTTP/1.1\r\n" + a.ask + "\r\n\r\n",
		RespHeader: "HTTP/1.1 200 OK\r\n" + a.header + "\r\n\r\n"}
}

// All of them go through a store, whose segments are small enough to split
// some, and those that are not compressed also come from a file.
func TestCall(t *testing.T) {
	lim := DefaultLimits
	lim.Segment = 64 << 10
	s, err := Open(t.TempDir(), lim)
	if err != nil {
		t.Fatal(err)
	}
	list := answers()
	for _, a := range list {
		r := a.record()
		tx := s.Begin(r.Kind, "", r.Method, r.URL)
		tx.Edit(func(to *Record) { to.Status, to.ReqHeader, to.RespHeader = r.Status, r.ReqHeader, r.RespHeader })
		for b := []byte(a.body); len(b) > 0; {
			n := min(len(b), 30_000)
			_, _ = tx.RespBody().Write(b[:n])
			b = b[n:]
		}
		tx.End(nil)
	}
	captured := len(list)
	for _, a := range answers() {
		if !strings.Contains(a.header, "Content-Encoding: gzip") || strings.Contains(a.header, "Connect-") {
			if _, err := s.Import(context.Background(), a.record(), nil, []byte(a.body)); err != nil {
				t.Fatal(err)
			}
			list = append(list, a)
		}
	}
	if err := s.Close(); err != nil {
		t.Fatal(err)
	}
	again, err := Reopen(s.Dir, lim)
	if err != nil {
		t.Fatal(err)
	}
	defer again.Close()
	records, err := Read(s.Dir)
	if err != nil || len(records) != len(list) {
		t.Fatal(err, len(records))
	}
	// Transactions end in the background, so they may be written in any order.
	for _, r := range records {
		a := list[r.ID-1]
		if (r.Call == nil) != (a.want == nil) || r.Call != nil && *r.Call != *a.want {
			t.Errorf("%s (imported: %v): got %+v, want %+v", a.name, int(r.ID) > captured, r.Call, a.want)
		}
	}
	for _, s := range []*Store{s, again} {
		for _, sum := range s.Page(Filter{Only: "error"}, 0, 1000, 0).Records {
			a := &list[sum.ID-1]
			if a.status == 200 && sum.GRPC == 0 {
				t.Errorf("%s: %+v", a.name, sum)
			}
			a.name = ""
		}
		for i := range list {
			a := &list[i]
			if a.name != "" && (a.want != nil && a.want.Code > 0 || strings.Contains(a.header, "Grpc-Status")) {
				t.Errorf("%s: not among the failed ones", a.name)
			}
			a.name = answers()[i%captured].name
		}
	}
}

// What was not kept to its end is not judged, even if it looks complete.
func TestCallCut(t *testing.T) {
	lim := DefaultLimits
	end := frame(0x80, "grpc-status:5")
	lim.Body = int64(len(end))
	s, err := Open(t.TempDir(), lim)
	if err != nil {
		t.Fatal(err)
	}
	for _, more := range []string{"", "x"} {
		tx := s.Begin("http", "", "POST", "https://a.test/")
		tx.Edit(func(r *Record) { r.RespHeader = "HTTP/1.1 200 OK\r\nContent-Type: application/grpc-web\r\n\r\n" })
		_, _ = tx.RespBody().Write([]byte(end + more))
		tx.End(nil)
	}
	if err := s.Close(); err != nil {
		t.Fatal(err)
	}
	if got := find(t, s, "state is error"); got != "1" {
		t.Errorf("%q", got)
	}
}

// endless has 3 GB of messages before the end, and counts what is read.
type endless struct {
	left int64
	head string
	tail io.Reader
	read int64
}

func (e *endless) Read(b []byte) (int, error) {
	if e.head != "" {
		n := copy(b, e.head)
		e.head = e.head[n:]
		return n, nil
	}
	if e.left == 0 {
		return e.tail.Read(b)
	}
	n := min(int64(len(b)), e.left)
	clear(b[:n])
	e.left -= n
	e.read += n
	return int(n), nil
}

type seekable struct{ endless }

func (e *seekable) skip(n int64) error {
	e.left -= n
	return nil
}

func TestLastFrameOfHugeBody(t *testing.T) {
	const size = 3 << 30
	body := func() endless {
		return endless{left: size, head: "\x00\xc0\x00\x00\x00", tail: strings.NewReader(frame(0x80, "grpc-status:5"))}
	}
	grown := func(f func() []byte) {
		t.Helper()
		var before, after runtime.MemStats
		runtime.ReadMemStats(&before)
		got := f()
		runtime.ReadMemStats(&after)
		if n := after.TotalAlloc - before.TotalAlloc; string(got) != "grpc-status:5" || n > 1<<20 {
			t.Errorf("%q with %d bytes of memory", got, n)
		}
	}
	e := &seekable{body()}
	grown(func() []byte { return lastFrame(e, 0x80, "") })
	if e.read > 1<<20 {
		t.Errorf("read %d bytes", e.read)
	}
	plain := body()
	grown(func() []byte { return lastFrame(&plain, 0x80, "") })
}

func TestUnpackLimit(t *testing.T) {
	a := answered{header: "Content-Type: application/grpc-web\r\nContent-Encoding: gzip", status: 200}
	for _, c := range []struct {
		size   int
		stored int64 // or 0 for what it is
		found  bool
	}{
		{unpackLimit / 2, unpackLimit, true},
		{unpackLimit, unpackLimit, false},
		// Little data can stand for a lot, and the only writer unpacks it.
		{unpackLeast / 2, 0, true},
		{unpackLimit / 2, 0, false},
	} {
		body := zipped(frame(0, strings.Repeat("\x00", c.size)) + frame(0x80, "grpc-status:5"))
		r := a.record()
		if r.Resp.Stored = c.stored; c.stored == 0 {
			r.Resp.Stored = int64(len(body))
		}
		if got := r.callIn(strings.NewReader(body)); (got != nil) != c.found {
			t.Errorf("%d in %d: %+v", c.size, r.Resp.Stored, got)
		}
	}
}

func FuzzCall(f *testing.F) {
	for _, a := range answers() {
		if len(a.body) < 1000 {
			f.Add(a.ask, a.header, a.body, a.status)
		}
	}
	f.Fuzz(func(_ *testing.T, ask, header, body string, status int) {
		a := answered{ask: ask, header: header, status: status}
		r := a.record()
		r.callIn(strings.NewReader(body))
	})
}

// Whoever waits for the end of a record must see what went wrong with it.
func TestDoneWhenJudged(t *testing.T) {
	s, err := Open(t.TempDir(), DefaultLimits)
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	s.Delay = 20 * time.Millisecond
	x := s.Begin("http", "", "POST", "https://a.test/x")
	x.Edit(func(r *Record) {
		r.Status, r.RespHeader = 200, "HTTP/1.1 200 OK\r\nContent-Type: application/grpc-web\r\n\r\n"
	})
	_, _ = x.RespBody().Write([]byte(frame(0x80, "grpc-status: 5\r\n")))
	x.End(nil)
	for until := time.Now().Add(5 * time.Second); ; time.Sleep(time.Millisecond) {
		r, done, err := s.Get(1)
		if err != nil {
			t.Fatal(err)
		}
		if done {
			if r.Call == nil || r.Call.Code != 5 {
				t.Fatalf("done, but the call is %+v", r.Call)
			}
			return
		}
		if time.Now().After(until) {
			t.Fatal("never done")
		}
	}
}
