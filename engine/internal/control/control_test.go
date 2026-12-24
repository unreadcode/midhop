package control

import (
	"bufio"
	"bytes"
	"compress/gzip"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"
	"time"

	"midhop/internal/capture"
	"midhop/internal/engine"
)

func newAPI(t *testing.T) (*capture.Store, *httptest.Server) {
	s, err := capture.Open(t.TempDir(), capture.DefaultLimits)
	if err != nil {
		t.Fatal(err)
	}
	e := &Engine{Store: s, Status: func() Status { return Status{SystemProxy: "off"} },
		SetSystemProxy: func(on bool) error { return errors.New("no") }, Shutdown: func(bool, int64) {}, Trusted: func() bool { return false }}
	srv := httptest.NewServer(e.Handler())
	t.Cleanup(func() { srv.Close(); s.Close() })
	return s, srv
}

func get(t *testing.T, url string) (string, *http.Response) {
	t.Helper()
	resp, err := http.Get(url)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	b, _ := io.ReadAll(resp.Body)
	return string(b), resp
}

func add(s *capture.Store, method, url, header, body string, status int) *capture.Tx {
	tx := s.Begin("http", "c", method, url)
	tx.Edit(func(r *capture.Record) { r.Status, r.RespHeader = status, header })
	_, _ = tx.RespBody().Write([]byte(body))
	return tx
}

func eventually(t *testing.T, ok func() bool) {
	t.Helper()
	for end := time.Now().Add(5 * time.Second); !ok(); time.Sleep(5 * time.Millisecond) {
		if time.Now().After(end) {
			t.Fatal("timed out")
		}
	}
}

func TestRecordsAndFilters(t *testing.T) {
	s, srv := newAPI(t)
	js := "HTTP/1.1 200 OK\r\nContent-Type: application/json; charset=utf-8\r\n\r\n"
	add(s, "GET", "https://a.test/Users", js, "{}", 200).End(nil)
	add(s, "POST", "https://a.test/login", "", "", 500).End(nil)
	add(s, "GET", "https://b.test/live", "HTTP/1.1 200 OK\r\ncontent-type: text/event-stream\r\n\r\n", "data: 1\n\n", 200)
	for q, want := range map[string]string{
		"":                                      "1 2 3",
		where("contains", "users"):              "1",
		where("contains", "get https://b.test"): "3",
		where("contains", "500"):                "2",
		"only=json":                             "1",
		"only=stream":                           "3",
		"only=error":                            "2",
		"after=1":                               "2 3",
		"host=a.test":                           "1 2",
		"host=a":                                "",
		"after=99":                              "",
		"offset=1":                              "2 3",
		"limit=1&" + where("contains", "get"):   "1",
	} {
		// Records move from memory to disk meanwhile; answers must not change.
		for range 20 {
			b, _ := get(t, srv.URL+"/records?"+q)
			var out struct {
				Total   int
				Records []capture.Summary
			}
			if err := json.Unmarshal([]byte(b), &out); err != nil {
				t.Fatal(err, b)
			}
			var ids []string
			for _, r := range out.Records {
				ids = append(ids, string(rune('0'+r.ID)))
			}
			if got := strings.Join(ids, " "); got != want {
				t.Fatalf("%q: got %q, want %q", q, got, want)
			}
			if q == "limit=1&"+where("contains", "get") && out.Total != 2 {
				t.Errorf("total %d, want 2", out.Total)
			}
		}
	}
	for _, q := range []string{"where=x", where("matches", "("), where("nonsense", "x")} {
		for _, path := range []string{"/records?", "/groups?", "/har?"} {
			if _, resp := get(t, srv.URL+path+q); resp.StatusCode != 400 {
				t.Errorf("%s%s: %d", path, q, resp.StatusCode)
			}
		}
	}
	if _, resp := get(t, srv.URL+"/records?offset=-1"); resp.StatusCode != 400 {
		t.Error("a negative offset was accepted")
	}
}

// where writes one condition of the filter form.
func where(op, value string) string {
	b, _ := json.Marshal([]capture.Condition{{Field: "summary", Op: op, Value: value}})
	return "where=" + url.QueryEscape(string(b))
}

func TestGroups(t *testing.T) {
	s, srv := newAPI(t)
	for _, u := range []string{"https://b.test/1", "http://a.test:8080?q=//x", "https://b.test", "https://c.test:443/#/y"} {
		status := 200
		if u == "https://b.test" {
			status = 404
		}
		add(s, "GET", u, "", "", status).End(nil)
	}
	for q, want := range map[string]string{
		"":                           `{"apps":[],"bytes":0,"hosts":[{"host":"a.test:8080","count":1,"alone":true},{"host":"b.test","count":2,"alone":true,"more":true},{"host":"c.test","count":1,"alone":true}],"marked":0,"total":4}`,
		"?after=2":                   `{"apps":[],"bytes":0,"hosts":[{"host":"b.test","count":1,"alone":true},{"host":"c.test","count":1,"alone":true}],"marked":0,"total":2}`,
		"?after=3&open=[\"c.test\"]": `{"apps":[],"bytes":0,"hosts":[{"host":"c.test","count":1,"alone":true}],"levels":{"c.test":{"paths":[]}},"marked":0,"total":1}`,
		"?open=[\"b.test\"]&host=b.test&path=/1&after=0&only=2xx": `{"apps":[],"bytes":0,"hosts":[{"host":"a.test:8080","count":1,"alone":true},{"host":"b.test","count":1,"alone":true,"more":true},{"host":"c.test","count":1,"alone":true}],"levels":{"b.test":{"paths":[{"name":"1","count":1}]}},"marked":0,"total":3}`,
		"?after=9": `{"apps":[],"bytes":0,"hosts":[],"marked":0,"total":0}`,
		// The counts tell what choosing a host would show. The chosen host
		// itself must not hide the others.
		"?only=error": `{"apps":[],"bytes":0,"hosts":[{"host":"b.test","count":1,"alone":true}],"marked":0,"total":1}`,
		"?" + where("contains", "GET http://a.test"): `{"apps":[],"bytes":0,"hosts":[{"host":"a.test:8080","count":1,"alone":true}],"marked":0,"total":1}`,
		"?host=c.test&" + where("contains", "b."):    `{"apps":[],"bytes":0,"hosts":[{"host":"b.test","count":2,"alone":true,"more":true}],"marked":0,"total":2}`,
		"?only=json&after=1":                         `{"apps":[],"bytes":0,"hosts":[],"marked":0,"total":0}`,
	} {
		if got, _ := get(t, srv.URL+"/groups"+q); strings.TrimSpace(got) != want {
			t.Errorf("%q: got %s, want %s", q, got, want)
		}
	}
	if _, resp := get(t, srv.URL+"/groups?after=x"); resp.StatusCode != 400 {
		t.Error("a bad after was accepted")
	}
}

// A response that never ends can be read while it arrives.
func TestRunningRecord(t *testing.T) {
	s, srv := newAPI(t)
	tx := add(s, "GET", "https://a.test/live", "", "data: 1\n\n", 200)
	body := func() string { b, _ := get(t, srv.URL+"/records/1/response"); return b }
	eventually(t, func() bool { return body() == "data: 1\n\n" })
	_, _ = tx.RespBody().Write([]byte("data: 2\n\n"))
	eventually(t, func() bool { return body() == "data: 1\n\ndata: 2\n\n" })
	if b, _ := get(t, srv.URL+"/records/1"); !strings.Contains(b, `"done":false`) || strings.Contains(b, "extents") {
		t.Error(b)
	}
	tx.End(nil)
	eventually(t, func() bool { b, _ := get(t, srv.URL+"/records/1"); return strings.Contains(b, `"done":true`) })
	if body() != "data: 1\n\ndata: 2\n\n" {
		t.Error("body changed once finished")
	}
	if b, _ := get(t, srv.URL+"/records/1/response?offset=6&limit=1"); b != "1" {
		t.Errorf("range: %q", b)
	}
	if _, resp := get(t, srv.URL+"/records/2"); resp.StatusCode != 404 {
		t.Error("unknown record:", resp.Status)
	}
}

func TestDecodedBody(t *testing.T) {
	s, srv := newAPI(t)
	var z bytes.Buffer
	w := gzip.NewWriter(&z)
	_, _ = w.Write([]byte(strings.Repeat("hello ", 1000)))
	w.Close()
	add(s, "GET", "https://a.test/", "HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\n\r\n", z.String(), 200).End(nil)
	add(s, "GET", "https://a.test/", "HTTP/1.1 200 OK\r\nContent-Encoding: lzma\r\n\r\n", "xyz", 200).End(nil)
	add(s, "GET", "https://a.test/", "HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\n\r\n", "not gzip", 200).End(nil)
	add(s, "GET", "https://a.test/", "HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\n\r\n", z.String()[:z.Len()-12], 200).End(nil)
	eventually(t, func() bool { b, _ := get(t, srv.URL+"/records/4/response"); return len(b) > 0 })
	if b, resp := get(t, srv.URL+"/records/1/response?decode=1"); len(b) != 6000 || resp.Header.Get("X-Encoding") != "" {
		t.Errorf("%d bytes, %v", len(b), resp.Header)
	}
	if b, resp := get(t, srv.URL+"/records/1/response"); b != z.String() || resp.Header.Get("X-Encoding") != "gzip" {
		t.Error("raw body altered")
	}
	if b, resp := get(t, srv.URL+"/records/2/response?decode=1"); b != "xyz" || resp.Header.Get("X-Encoding") != "lzma" {
		t.Errorf("%q, %v", b, resp.Header)
	}
	if b, _ := get(t, srv.URL+"/records/3/response?decode=1"); b != "not gzip" {
		t.Errorf("%q", b)
	}
	if b, _ := get(t, srv.URL+"/records/4/response?decode=1"); !strings.HasPrefix(b, "hello ") {
		t.Errorf("a cut body lost its start: %q", b)
	}
}

func TestEvents(t *testing.T) {
	s, srv := newAPI(t)
	resp, err := http.Get(srv.URL + "/events")
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	sc := bufio.NewScanner(resp.Body)
	next := func() string {
		for sc.Scan() {
			if strings.HasPrefix(sc.Text(), "data:") {
				return sc.Text()
			}
		}
		t.Fatal("stream ended")
		return ""
	}
	if e := next(); !strings.Contains(e, `"count":0`) || !strings.Contains(e, fmt.Sprintf(`"protocol":%d,`, Protocol)) {
		t.Error(e)
	}
	add(s, "GET", "https://a.test/", "", "", 200).End(nil)
	if e := next(); !strings.Contains(e, `"count":1`) {
		t.Error(e)
	}
}

func TestSystemProxyErrorsAreReported(t *testing.T) {
	_, srv := newAPI(t)
	for body, code := range map[string]int{`{"on":true}`: 412, `{"on":true,"untrusted":true}`: 409, `{"on":false}`: 409, `{}`: 400} {
		req, _ := http.NewRequest("PUT", srv.URL+"/system-proxy", strings.NewReader(body))
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		resp.Body.Close()
		if resp.StatusCode != code {
			t.Errorf("%s: %d, want %d", body, resp.StatusCode, code)
		}
	}
}

func newServer(t *testing.T, e *Engine) string {
	srv := httptest.NewServer(e.Handler())
	t.Cleanup(srv.Close)
	return srv.URL
}

func TestMarksRecordingAndChosenHAR(t *testing.T) {
	s, srv := newAPI(t)
	for _, u := range []string{"https://a.test/1", "https://a.test/2", "https://a.test/3"} {
		add(s, "GET", u, "", "", 200).End(nil)
	}
	put := func(path, body string) (string, int) {
		t.Helper()
		req, _ := http.NewRequest("PUT", srv.URL+path, strings.NewReader(body))
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		defer resp.Body.Close()
		b, _ := io.ReadAll(resp.Body)
		return string(b), resp.StatusCode
	}
	if b, code := put("/marks", `{"ids":[1,3],"on":true}`); code != 200 {
		t.Error(b)
	}
	if b, _ := get(t, srv.URL+"/records?marked=1&after=2&sort=-id"); !strings.Contains(b, `"total":2`) || strings.Index(b, "/3") > strings.Index(b, "/1") || !strings.Contains(b, `"searching":false`) {
		t.Error(b)
	}
	if b, code := put("/recording", `{"on":false}`); code != 200 || !strings.Contains(b, `"paused":true`) || !s.Paused() {
		t.Error(b)
	}
	if b, code := put("/recording", `{}`); code != 400 {
		t.Error(b)
	}
	if b, _ := put("/recording", `{"on":true}`); !strings.Contains(b, `"paused":false`) || s.Paused() {
		t.Error(b)
	}
	if b, _ := get(t, srv.URL+"/har?ids=3,1,99"); strings.Count(b, `"url"`) != 2 || strings.Contains(b, "a.test/2") {
		t.Error(b)
	}
	if _, resp := get(t, srv.URL+"/har?ids=1,x"); resp.StatusCode != 400 {
		t.Error("bad ids were accepted")
	}
}

func TestReplayHearsThatTheAppGaveUp(t *testing.T) {
	asked, gone := make(chan bool), make(chan bool)
	base := newServer(t, &Engine{Replay: func(ctx context.Context, _ engine.Replay) (int64, error) {
		close(asked)
		<-ctx.Done()
		close(gone)
		return 0, ctx.Err()
	}})
	ctx, cancel := context.WithCancel(t.Context())
	req, _ := http.NewRequestWithContext(ctx, "POST", base+"/replay", strings.NewReader(`{"url": "wss://a.test/"}`))
	go func() { <-asked; cancel() }()
	if resp, err := http.DefaultClient.Do(req); err == nil {
		resp.Body.Close()
		t.Error("answered", resp.Status)
	}
	select {
	case <-gone:
	case <-time.After(5 * time.Second):
		t.Fatal("still waits")
	}
}
