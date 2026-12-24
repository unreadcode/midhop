package engine

import (
	"bufio"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strconv"
	"strings"
	"testing"

	"midhop/internal/capture"
	"midhop/internal/rules"
)

func freePort(t *testing.T) int {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	return ln.Addr().(*net.TCPAddr).Port
}

// plainClient knows nothing of the proxy and does not follow redirects.
func plainClient(t *testing.T) *http.Client {
	tr := &http.Transport{}
	t.Cleanup(tr.CloseIdleConnections)
	return &http.Client{Transport: tr, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
}

func TestReverse(t *testing.T) {
	l := newLab(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		b, _ := io.ReadAll(r.Body)
		w.Header().Add("Set-Cookie", "a=1; Domain=example.com; Path=/v2/x; Secure; HttpOnly; SameSite=None")
		w.Header().Add("Set-Cookie", "b=2; Path=/")
		switch r.URL.Path {
		case "/v2/there":
			w.Header().Set("Location", "https://example.com/v2/next?x=1")
			w.WriteHeader(302)
		case "/v2/path":
			w.Header().Set("Location", "/v2/next")
			w.WriteHeader(302)
		case "/v2/away":
			w.Header().Set("Location", "https://example.com.evil.test/")
			w.WriteHeader(302)
		}
		fmt.Fprintf(w, "%s %s %s %s %s %s", r.Method, r.Host, r.RequestURI, r.Header.Get("Origin"), r.Header.Get("Referer"), b)
	}), true, true, capture.DefaultLimits)
	l.e.Rules = new(rules.Set)
	if err := l.e.Rules.Replace([]rules.Rule{{On: true, Kind: rules.Block, URL: "example.com/v2/blocked", Status: 451}}); err != nil {
		t.Fatal(err)
	}
	p := freePort(t)
	if failed := l.e.SetReverse([]Reverse{{Port: p, To: " example.com/v2/ "}}); len(failed) > 0 {
		t.Fatal(failed)
	}
	here := "http://127.0.0.1:" + strconv.Itoa(p)
	c := plainClient(t)
	ask := func(method, path, body string) (*http.Response, string) {
		t.Helper()
		req, _ := http.NewRequest(method, here+path, strings.NewReader(body))
		req.Header.Set("Origin", here)
		req.Header.Set("Referer", here+"/page")
		resp, err := c.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		defer resp.Body.Close()
		b, _ := io.ReadAll(resp.Body)
		return resp, string(b)
	}
	resp, got := ask("POST", "/a%2Fb?q=1", "hello")
	if want := "POST example.com /v2/a%2Fb?q=1 https://example.com https://example.com/page hello"; got != want {
		t.Errorf("%q, want %q", got, want)
	}
	if got := fmt.Sprint(resp.Header["Set-Cookie"]); got != "[a=1; Path=/x; HttpOnly b=2; Path=/]" {
		t.Error(got)
	}
	for path, want := range map[string]string{"/there": here + "/next?x=1", "/path": "/next", "/away": "https://example.com.evil.test/"} {
		if resp, _ := ask("GET", path, ""); resp.Header.Get("Location") != want {
			t.Errorf("%s leads to %q", path, resp.Header.Get("Location"))
		}
	}
	if resp, _ := ask("GET", "/blocked", ""); resp.StatusCode != 451 {
		t.Error("the rules do not apply:", resp.StatusCode)
	}
	// It is no way into the proxy.
	conn, err := net.Dial("tcp", "127.0.0.1:"+strconv.Itoa(p))
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	io.WriteString(conn, "CONNECT example.com:443 HTTP/1.1\r\nHost: example.com:443\r\n\r\n")
	if resp, err := http.ReadResponse(bufio.NewReader(conn), nil); err != nil || resp.StatusCode != 405 {
		t.Error(resp, err)
	}
	c.CloseIdleConnections()

	rs := l.records(t)
	if len(rs) != 5 {
		t.Fatal(len(rs))
	}
	// The record has what the server received and sent.
	r := rs[0]
	if r.URL != "https://example.com/v2/a%2Fb?q=1" || !strings.Contains(r.ReqHeader, "Host: example.com\r\n") ||
		!strings.Contains(r.RespHeader, "Domain=example.com") || body(t, l, r.Req) != "hello" {
		t.Errorf("%+v", r)
	}
	if !strings.HasPrefix(r.ReqHeader, "POST /") {
		t.Errorf("%q", r.ReqHeader)
	}
}

func TestReverseWebSocket(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		c, _, _ := http.NewResponseController(w).Hijack()
		defer c.Close()
		io.WriteString(c, "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\r\n\x81\x02hi\x88\x00")
	}))
	defer srv.Close()
	l := newLab(t, http.NotFoundHandler(), false, false, capture.DefaultLimits)
	p := freePort(t)
	if failed := l.e.SetReverse([]Reverse{{Port: p, To: srv.URL}}); len(failed) > 0 {
		t.Fatal(failed)
	}
	c, err := net.Dial("tcp", "127.0.0.1:"+strconv.Itoa(p))
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	io.WriteString(c, "GET /ws HTTP/1.1\r\nHost: x\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n\r\n")
	b, _ := io.ReadAll(c)
	if !strings.HasSuffix(string(b), "\x81\x02hi\x88\x00") {
		t.Errorf("%q", b)
	}
	if rs := l.records(t); len(rs) != 1 || rs[0].Kind != "websocket" || len(rs[0].Frames) != 2 {
		t.Errorf("%+v", rs)
	}
}

func TestReversePorts(t *testing.T) {
	named := func(name string) *httptest.Server {
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { io.WriteString(w, name) }))
		t.Cleanup(srv.Close)
		return srv
	}
	one, two := named("one"), named("two")
	l := newLab(t, http.NotFoundHandler(), false, false, capture.DefaultLimits)
	c := plainClient(t)
	get := func(host string, p int) string {
		resp, err := c.Get("http://" + net.JoinHostPort(host, strconv.Itoa(p)))
		if err != nil {
			return ""
		}
		defer resp.Body.Close()
		b, _ := io.ReadAll(resp.Body)
		return string(b)
	}
	p, q := freePort(t), freePort(t)
	if failed := l.e.SetReverse([]Reverse{{Port: p, To: one.URL}, {Port: q, To: two.URL}}); len(failed) > 0 {
		t.Fatal(failed)
	}
	if get("127.0.0.1", p) != "one" || get("127.0.0.1", q) != "two" {
		t.Fatal("not there")
	}
	// The client's idle connection must not lead to the old server.
	if failed := l.e.SetReverse([]Reverse{{Port: p, To: two.URL}}); len(failed) > 0 {
		t.Fatal(failed)
	}
	if got := get("127.0.0.1", p); got != "two" {
		t.Errorf("%q", got)
	}
	if got := get("127.0.0.1", q); got != "" {
		t.Errorf("still open: %q", got)
	}

	// Other devices reach them only while the proxy is shared.
	ip := ownIP(t)
	if get(ip, p) != "" {
		t.Error("open to others")
	}
	if err := l.e.Share(ip); err != nil {
		t.Fatal(err)
	}
	if got := get(ip, p); got != "two" {
		t.Errorf("shared: %q", got)
	}
	// An address of its own that is not known as such from the start.
	if failed := l.e.SetReverse([]Reverse{{Port: p, To: two.URL}, {Port: q, To: fmt.Sprintf("http://%s/more", net.JoinHostPort(ip, strconv.Itoa(q)))}}); len(failed) > 0 {
		t.Fatal(failed)
	}
	if got := get("127.0.0.1", q); !strings.Contains(got, "leads back to itself") {
		t.Errorf("a loop: %q", got)
	}
	if err := l.e.Share(""); err != nil {
		t.Fatal(err)
	}
	if get(ip, p) != "" || get("127.0.0.1", p) != "two" {
		t.Error("sharing ended wrongly")
	}

	// Some do not work, the others do.
	taken, err := net.Listen("tcp", ":0")
	if err != nil {
		t.Fatal(err)
	}
	defer taken.Close()
	busy := Reverse{Port: taken.Addr().(*net.TCPAddr).Port, To: one.URL}
	own, _ := strconv.Atoi(port(l.e.Addr()))
	list := []Reverse{
		{Port: q, To: one.URL}, busy, {Port: q, To: two.URL}, {Port: own, To: one.URL},
		{Port: freePort(t), To: fmt.Sprintf("http://localhost:%d", q)}, {Port: 9, To: ""}, {Port: 0, To: one.URL},
	}
	if failed := l.e.SetReverse(list); len(failed) != 6 || failed[list[0]] != nil {
		t.Errorf("%v", failed)
	}
	if get("127.0.0.1", q) != "one" {
		t.Error("the good one does not work")
	}
	shown := []Reverse{busy, list[0]}
	l.e.Explain(shown)
	if shown[0].Problem == "" || shown[1].Problem != "" {
		t.Errorf("%+v", shown)
	}
	l.e.Close()
	if get("127.0.0.1", q) != "" {
		t.Error("open after the end")
	}
}

func TestReverseAddresses(t *testing.T) {
	for in, want := range map[string]string{
		"api.test": "https://api.test", "localhost:3000": "http://localhost:3000", "http://A.test/x/": "http://A.test/x",
		"[::1]:80": "http://[::1]:80", "": "", "ftp://a": "", "https://a?b": "", "https://u:p@a": "", "https://": "", "a b": "",
	} {
		got, err := Reverse{Port: 9, To: in}.Clean()
		if (err == nil) != (want != "") || err == nil && got.To != want {
			t.Errorf("%q: %q %v", in, got.To, err)
		}
	}
	if u, _ := url.Parse("http://[::1]:80"); withPort(u) != "[::1]:80" {
		t.Error(withPort(u))
	}
}
