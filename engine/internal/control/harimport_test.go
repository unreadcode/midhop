package control

import (
	"encoding/json"
	"fmt"
	"net/http"
	"strings"
	"testing"

	"tapira/internal/capture"
)

func post(t *testing.T, url, body string) (int, map[string]any) {
	t.Helper()
	resp, err := http.Post(url, "application/json", strings.NewReader(body))
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	var v map[string]any
	if err := json.NewDecoder(resp.Body).Decode(&v); err != nil {
		t.Fatal(err)
	}
	return resp.StatusCode, v
}

const chrome = "\xef\xbb\xbf" + `{"log": {"version": "1.2", "creator": {"name": "WebInspector"}, "pages": [{"id": "page_1"}], "entries": [
{"_initiator": {"type": "other"}, "_resourceType": "document", "serverIPAddress": "[2001:db8::1]", "startedDateTime": "2026-01-02T03:04:05.678Z", "time": 100.5,
 "request": {"method": "post", "url": "https://a.test/login?x=1#top", "httpVersion": "http/2.0", "headers": [{"name": ":method", "value": "POST"}, {"name": "content-encoding", "value": "gzip"}],
  "postData": {"mimeType": "application/x-www-form-urlencoded", "params": [{"name": "a b", "value": "ü"}]}},
 "response": {"status": 200, "statusText": "", "httpVersion": "h2", "headers": [{"name": "content-type", "value": "application/json"}, {"name": "content-encoding", "value": "br"}, {"name": "set-cookie", "value": "a=1\nb=2"}],
  "content": {"size": 13, "mimeType": "application/json", "text": "{\"hello\": 42}"}},
 "timings": {"blocked": 10, "dns": 5, "ssl": 12, "connect": 20, "send": 0.5, "wait": 25, "receive": 40}},
{"startedDateTime": "bad", "time": -1, "request": {"method": "GET", "url": "data:image/png;base64,AA", "headers": []}, "response": {"status": 200, "content": {}}},
{"startedDateTime": "2026-01-02T03:04:06Z", "time": 5, "request": {"method": "GET", "url": "http://b.test:8080/x.png", "httpVersion": "HTTP/1.1", "headers": [{"name": "Host", "value": "b.test:8080"}]},
 "response": {"status": 200, "statusText": "OK", "httpVersion": "HTTP/1.1", "headers": [{"name": "Content-Type", "value": "image/png"}], "content": {"size": 3, "text": "/wD+", "encoding": "base64"}}, "timings": {"wait": 99}},
{"startedDateTime": "2026-01-02T03:04:07Z", "time": 5, "request": {"method": "GET", "url": "https://b.test/failed", "headers": []}, "response": {"status": 0, "_error": "net::ERR_FAILED", "content": {"size": 900}}},
{"startedDateTime": "2026-01-02T03:04:08Z", "time": 9, "_resourceType": "websocket", "request": {"method": "GET", "url": "wss://b.test/ws", "headers": []},
 "response": {"status": 101, "headers": [{"name": "Sec-WebSocket-Extensions", "value": "permessage-deflate"}], "content": {"size": 0}}, "timings": {"wait": 3},
 "_webSocketMessages": [{"type": "send", "time": 1767323048.5, "opcode": 1, "data": "hi"}, {"type": "receive", "time": 1767323049, "opcode": 2, "data": "/wA="}]}
]}, "more": [1, 2]}`

func TestImport(t *testing.T) {
	s, srv := newAPI(t)
	add(s, "GET", "https://own.test/", "", "", 200).End(nil)
	s.Pause(true) // is about the traffic only
	code, v := post(t, srv.URL+"/har?name=my.har", chrome)
	if code != 200 || v["count"] != 4.0 || v["first"] != 2.0 || v["error"] != nil {
		t.Fatal(code, v)
	}
	get2 := func(id int) (r capture.Record) {
		t.Helper()
		eventually(t, func() bool {
			var err error
			r, _, err = s.Get(int64(id))
			b, _ := get(t, fmt.Sprint(srv.URL, "/records/", id))
			return err == nil && strings.Contains(b, `"done":true`) && r.Req.Stored+r.Resp.Stored > 0 || id%4 == 0 // has none
		})
		return r
	}
	r := get2(2)
	if r.Method != "POST" || r.URL != "https://a.test/login?x=1" || r.Proto != "HTTP/2.0" || r.App != "my.har" || r.Server != "[2001:db8::1]:443" ||
		r.Start.UnixMilli() != 1767323045678 || r.Duration != 100500 || r.FirstByte != 60500 {
		t.Errorf("%+v", r)
	}
	if s := r.Setup; s == nil || *s != (capture.Setup{At: 10000, DNS: 5000, Connect: 8000, TLS: 12000}) {
		t.Errorf("%+v", s)
	}
	if r.ReqHeader != ":method: POST\r\ncontent-encoding: gzip\r\n\r\n" ||
		r.RespHeader != "HTTP/2.0 200 OK\r\ncontent-type: application/json\r\ncontent-encoding: br\r\nset-cookie: a=1\r\nset-cookie: b=2\r\n\r\n" {
		t.Errorf("%q %q", r.ReqHeader, r.RespHeader)
	}
	// The headers name encodings that the file has undone.
	if b, resp := get(t, srv.URL+"/records/2/response?decode=1"); b != `{"hello": 42}` || resp.Header.Get("X-Encoding") != "" {
		t.Errorf("%q %v", b, resp.Header)
	}
	if b, _ := get(t, srv.URL+"/records/2/request?decode=1"); b != "a+b=%C3%BC" {
		t.Errorf("%q", b)
	}
	r = get2(3)
	if b, _ := get(t, srv.URL+"/records/3/response"); b != "\xff\x00\xfe" || r.FirstByte != 5000 {
		t.Errorf("%q", b)
	}
	if r = get2(4); r.Error != "net::ERR_FAILED" || r.Status != 0 || r.RespHeader != "" || r.Resp.Size != 900 || r.Resp.Truncated != "import" {
		t.Errorf("%+v", r)
	}
	if r = get2(5); r.Kind != "websocket" || r.URL != "https://b.test/ws" {
		t.Errorf("%+v", r)
	}
	if _, ms := messages(t, srv.URL+"/records/5/messages"); len(ms) != 2 || string(ms[0].Data) != "hi" || !ms[0].Client || ms[0].At != 500000 || string(ms[1].Data) != "\xff\x00" {
		t.Errorf("%+v", ms)
	}

	// What is exported comes back the same.
	har, _ := get(t, srv.URL+"/har?ids=2,3,4,5")
	if code, v = post(t, srv.URL+"/har?name=my.har", har); code != 200 || v["count"] != 4.0 {
		t.Fatal(code, v, har)
	}
	for id := 2; id <= 5; id++ {
		a, b := get2(id), get2(id+4)
		for _, r := range []*capture.Record{&a, &b} {
			r.ID, r.Req.Extents, r.Resp.Extents, r.Server = 0, nil, nil, ""
		}
		if !a.Start.Equal(b.Start) {
			t.Error(a.Start, b.Start)
		}
		b.Start = a.Start
		x, _ := json.Marshal(a)
		y, _ := json.Marshal(b)
		if string(x) != string(y) {
			t.Errorf("%d\n%s\n%s", id, x, y)
		}
	}
}

func TestImportDamaged(t *testing.T) {
	s, srv := newAPI(t)
	entry := `{"startedDateTime": "2026-01-02T03:04:06Z", "time": "odd", "request": {"method": "GET", "url": "http://b.test/"}, "response": {"status": 200}}`
	for body, want := range map[string]string{
		"":                         "not a HAR",
		"[1]":                      "not a HAR",
		`{"a": 1}`:                 "not a HAR",
		`{"log": {"entries": {}}}`: "not a HAR",
		`{"log": {"entries": []}}`: "no requests",
		`{"log": {"entries": [{"request": {"url"`: "too early",
		"text": "",
	} {
		if code, v := post(t, srv.URL+"/har", body); code != 400 || !strings.Contains(fmt.Sprint(v["error"]), want) {
			t.Errorf("%q: %d %v", body, code, v)
		}
	}
	code, v := post(t, srv.URL+"/har", `{"log": {"entries": [`+entry+","+entry+`, {"requ`)
	if code != 200 || v["count"] != 2.0 || v["error"] != "the file ends too early" || s.Count() != 2 {
		t.Error(code, v)
	}
}
