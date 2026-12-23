package engine

import (
	"bufio"
	"bytes"
	"context"
	"crypto/sha1"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"encoding/base64"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"runtime"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"tapira/internal/ca"
	"tapira/internal/capture"
	"tapira/internal/dial"
	"tapira/internal/rules"
)

// clash is a stand-in for a local rule-based proxy. Like mihomo, it answers
// CONNECT before it has connected.
type clash struct {
	ln    net.Listener
	hosts sync.Map     // host -> host:port to use instead
	loop  atomic.Value // when set, everything is sent to this HTTP proxy
	seen  atomic.Int64
}

func newClash(t testing.TB) *clash {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	c := &clash{ln: ln}
	t.Cleanup(func() { ln.Close() })
	go func() {
		for {
			conn, err := ln.Accept()
			if err != nil {
				return
			}
			go c.serve(conn)
		}
	}()
	return c
}

func (c *clash) serve(conn net.Conn) {
	defer conn.Close()
	br := bufio.NewReader(conn)
	req, err := http.ReadRequest(br)
	if err != nil || req.Method != "CONNECT" {
		return
	}
	c.seen.Add(1)
	io.WriteString(conn, "HTTP/1.1 200 Connection established\r\n\r\n")
	var up net.Conn
	if l, _ := c.loop.Load().(string); l != "" {
		if up, err = net.Dial("tcp", l); err != nil {
			return
		}
		fmt.Fprintf(up, "CONNECT %s HTTP/1.1\r\nHost: %s\r\n\r\n", req.Host, req.Host)
		ubr := bufio.NewReader(up)
		resp, err := http.ReadResponse(ubr, req)
		if err != nil || resp.StatusCode != 200 {
			up.Close()
			return
		}
	} else {
		h, _, _ := net.SplitHostPort(req.Host)
		to, ok := c.hosts.Load(h)
		if !ok {
			return
		}
		if up, err = net.Dial("tcp", to.(string)); err != nil {
			return
		}
	}
	defer up.Close()
	go func() { io.Copy(up, br); up.(*net.TCPConn).CloseWrite() }()
	io.Copy(conn, up)
}

type lab struct {
	e     *Engine
	clash *clash
	srv   *httptest.Server
	pool  *x509.CertPool // trusts the engine's CA
}

func newLab(t testing.TB, h http.Handler, h2, viaClash bool, lim capture.Limits, set ...func(*http.Server)) *lab {
	srv := httptest.NewUnstartedServer(h)
	srv.EnableHTTP2 = h2
	for _, f := range set {
		f(srv.Config)
	}
	srv.StartTLS()
	t.Cleanup(srv.Close)
	srvCA := x509.NewCertPool()
	srvCA.AddCert(srv.Certificate())
	root, err := ca.Load(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	store, err := capture.Open(t.TempDir(), lim)
	if err != nil {
		t.Fatal(err)
	}
	l := &lab{srv: srv, pool: x509.NewCertPool()}
	l.pool.AddCert(root.Cert)
	d := &dial.Dialer{}
	if viaClash {
		l.clash = newClash(t)
		// example.com is in httptest's certificate and is never resolved here.
		l.clash.hosts.Store("example.com", srv.Listener.Addr().String())
		d.Upstream = &url.URL{Scheme: "http", Host: l.clash.ln.Addr().String()}
	}
	l.e = &Engine{CA: root, Dialer: d, Store: store, Roots: srvCA}
	if err := l.e.Listen("127.0.0.1:0"); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { l.e.Close(); store.Close() })
	return l
}

func (l *lab) client(h2 bool) *http.Client {
	var p http.Protocols
	p.SetHTTP2(h2)
	p.SetHTTP1(!h2)
	return &http.Client{Transport: &http.Transport{
		Proxy:              http.ProxyURL(&url.URL{Scheme: "http", Host: l.e.Addr()}),
		TLSClientConfig:    &tls.Config{RootCAs: l.pool},
		Protocols:          &p,
		DisableCompression: true,
	}}
}

func (l *lab) records(t testing.TB) []capture.Record {
	t.Helper()
	l.e.Close()
	if err := l.e.Store.Close(); err != nil {
		t.Fatal(err)
	}
	rs, err := capture.Read(l.e.Store.Dir)
	if err != nil {
		t.Fatal(err)
	}
	return rs
}

func body(t testing.TB, l *lab, b capture.Body) string {
	var s strings.Builder
	if err := b.Copy(l.e.Store.Dir, &s); err != nil {
		t.Fatal(err)
	}
	return s.String()
}

func sse(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "text/event-stream")
	for i := range 5 {
		fmt.Fprintf(w, "data: %d %d\n\n", i, time.Now().UnixMicro())
		w.(http.Flusher).Flush()
		time.Sleep(60 * time.Millisecond)
	}
}

// Events must arrive one by one, through an upstream proxy, on both protocols.
func TestSSEThroughUpstream(t *testing.T) {
	for _, h2 := range []bool{false, true} {
		t.Run(fmt.Sprintf("h2=%v", h2), func(t *testing.T) {
			l := newLab(t, http.HandlerFunc(sse), h2, true, capture.DefaultLimits)
			resp, err := l.client(h2).Get("https://example.com/sse?x=1")
			if err != nil {
				t.Fatal(err)
			}
			if want := 1 + map[bool]int{true: 1}[h2]; resp.ProtoMajor != want {
				t.Fatalf("protocol %s", resp.Proto)
			}
			sc, n := bufio.NewScanner(resp.Body), 0
			for sc.Scan() {
				var i int
				var at int64
				if k, _ := fmt.Sscanf(sc.Text(), "data: %d %d", &i, &at); k == 2 {
					n++
					if lag := time.Now().UnixMicro() - at; lag > 40_000 {
						t.Errorf("event %d arrived %d us late", i, lag)
					}
				}
			}
			if n != 5 {
				t.Fatalf("got %d events", n)
			}
			rs := l.records(t)
			if len(rs) != 1 || rs[0].URL != "https://example.com/sse?x=1" || rs[0].Status != 200 {
				t.Fatalf("records: %+v", rs)
			}
			if got := body(t, l, rs[0].Resp); strings.Count(got, "data:") != 5 {
				t.Fatalf("captured %q", got)
			}
			if len(rs[0].Resp.Extents) != 5 {
				t.Errorf("event timing lost: %d extents", len(rs[0].Resp.Extents))
			}
		})
	}
}

func TestClientAddr(t *testing.T) {
	for in, want := range map[string]string{
		"[::]:9080":        "127.0.0.1:9080",
		"0.0.0.0:9080":     "127.0.0.1:9080",
		"127.0.0.1:9080":   "127.0.0.1:9080",
		"192.168.1.5:9080": "192.168.1.5:9080",
	} {
		if got := clientAddr(in); got != want {
			t.Errorf("%s: got %s, want %s", in, got, want)
		}
	}
}

// Stopping the engine in the middle of a response, like Ctrl-C during a stream,
// must not lose the request.
func TestCloseKeepsActiveRequests(t *testing.T) {
	for _, h2 := range []bool{false, true} {
		t.Run(fmt.Sprintf("h2=%v", h2), func(t *testing.T) {
			for range 20 {
				l := newLab(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
					io.WriteString(w, "data: 1\n\n")
					w.(http.Flusher).Flush()
					<-r.Context().Done()
				}), h2, true, capture.DefaultLimits)
				resp, err := l.client(h2).Get("https://example.com/sse")
				if err != nil {
					t.Fatal(err)
				}
				if _, err := io.ReadFull(resp.Body, make([]byte, 9)); err != nil {
					t.Fatal(err)
				}
				rs := l.records(t)
				resp.Body.Close()
				if len(rs) != 1 || rs[0].Status != 200 || rs[0].Error == "" {
					t.Fatalf("records: %+v", rs)
				}
				if got := body(t, l, rs[0].Resp); got != "data: 1\n\n" {
					t.Fatalf("captured %q", got)
				}
			}
		})
	}
}

// Header order and case survive in both directions on HTTP/1.1.
func TestHeaderFidelity(t *testing.T) {
	ln, _ := net.Listen("tcp", "127.0.0.1:0")
	defer ln.Close()
	got := make(chan string, 1)
	go func() {
		c, err := ln.Accept()
		if err != nil {
			return
		}
		defer c.Close()
		b, _ := peekHeader(bufio.NewReaderSize(c, maxHeader))
		got <- string(b)
		io.WriteString(c, "HTTP/1.1 200 Fine\r\nx-lower: 1\r\nX-UPPER: 2\r\nContent-Length: 2\r\nx-lower: 3\r\n\r\nok")
	}()
	l := newLab(t, http.NotFoundHandler(), false, false, capture.DefaultLimits)
	c, err := net.Dial("tcp", l.e.Addr())
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	host := ln.Addr().String()
	fmt.Fprintf(c, "GET http://%s/a?b HTTP/1.1\r\nzeta: 1\r\nHOST: %s\r\nProxy-Connection: keep-alive\r\naLpHa: 2\r\n\r\n", host, host)
	if want := "GET /a?b HTTP/1.1\r\nzeta: 1\r\nHOST: " + host + "\r\naLpHa: 2\r\n\r\n"; <-got != want {
		t.Error("request header was altered")
	}
	want := "HTTP/1.1 200 Fine\r\nx-lower: 1\r\nX-UPPER: 2\r\nContent-Length: 2\r\nx-lower: 3\r\n\r\nok"
	buf := make([]byte, len(want))
	if _, err := io.ReadFull(c, buf); err != nil || string(buf) != want {
		t.Errorf("response %q, %v", buf, err)
	}
}

func TestUploadsAndKeepAlive(t *testing.T) {
	for _, h2 := range []bool{false, true} {
		l := newLab(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			h := sha256.New()
			n, _ := io.Copy(h, r.Body)
			fmt.Fprintf(w, "%d %x %s", n, h.Sum(nil), r.Trailer.Get("X-Sum"))
		}), h2, true, capture.DefaultLimits)
		cl := l.client(h2)
		data := bytes.Repeat([]byte("0123456789abcdef"), 200_000)
		sum := sha256.Sum256(data)
		for i := range 6 {
			var rd io.Reader = bytes.NewReader(data)
			if i%2 == 1 {
				rd = struct{ io.Reader }{rd} // unknown length: chunked
			}
			req, _ := http.NewRequest("POST", "https://example.com/up", rd)
			want := fmt.Sprintf("%d %x ", len(data), sum)
			if i%2 == 1 {
				req.Trailer = http.Header{"X-Sum": {"t"}}
				want += "t"
			}
			if i == 2 {
				req.Header.Set("Expect", "100-continue")
			}
			resp, err := cl.Do(req)
			if err != nil {
				t.Fatal(err)
			}
			b, _ := io.ReadAll(resp.Body)
			resp.Body.Close()
			if string(b) != want {
				t.Fatalf("h2=%v #%d: got %s want %s", h2, i, b, want)
			}
		}
		if n := l.clash.seen.Load(); n != 1 {
			t.Errorf("h2=%v: %d upstream connections, want 1", h2, n)
		}
	}
}

// gRPC depends on trailers, on "trailers-only" responses, and on both sides
// streaming at once.
func TestGRPCShapes(t *testing.T) {
	l := newLab(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/grpc")
		if r.URL.Path == "/fail" {
			w.Header().Set("Grpc-Status", "5")
			return
		}
		w.Header().Set("Trailer", "Grpc-Status")
		w.WriteHeader(200)
		w.(http.Flusher).Flush()
		b := make([]byte, 1)
		for {
			if _, err := r.Body.Read(b); err != nil {
				break
			}
			w.Write(bytes.ToUpper(b))
			w.(http.Flusher).Flush()
		}
		w.Header().Set("Grpc-Status", "0")
	}), true, true, capture.DefaultLimits)
	cl := l.client(true)
	pr, pw := io.Pipe()
	req, _ := http.NewRequest("POST", "https://example.com/bidi", pr)
	req.Header.Set("Te", "trailers")
	resp, err := cl.Do(req) // returns before anything is sent
	if err != nil {
		t.Fatal(err)
	}
	for _, c := range "abc" {
		pw.Write([]byte(string(c)))
		b := make([]byte, 1)
		if _, err := io.ReadFull(resp.Body, b); err != nil || string(b) != strings.ToUpper(string(c)) {
			t.Fatalf("got %q, %v", b, err)
		}
	}
	pw.Close()
	io.Copy(io.Discard, resp.Body)
	if s := resp.Trailer.Get("Grpc-Status"); s != "0" {
		t.Errorf("trailer %q", s)
	}
	resp, err = cl.Post("https://example.com/fail", "application/grpc", nil)
	if err != nil {
		t.Fatal(err)
	}
	if resp.Header.Get("Grpc-Status") != "5" {
		t.Error("trailers-only status lost")
	}
	// Both answered with 200, so only this tells the call that failed.
	for end := time.Now().Add(5 * time.Second); ; time.Sleep(5 * time.Millisecond) {
		if _, n := l.e.Store.List(capture.Filter{Only: "error"}, 0, 10); n == 1 {
			break
		} else if time.Now().After(end) {
			t.Fatalf("%d failed calls, want 1", n)
		}
	}
	list, _ := l.e.Store.List(capture.Filter{}, 0, 10)
	for _, s := range list {
		if want := map[bool]int{true: 5}[strings.HasSuffix(s.URL, "/fail")]; s.GRPC != want {
			t.Errorf("%s: gRPC status %d, want %d", s.URL, s.GRPC, want)
		}
	}
}

func TestWebSocket(t *testing.T) { testWebSocket(t, false) }

// A rule may send a WebSocket to another server, too.
func TestWebSocketToOtherServer(t *testing.T) { testWebSocket(t, true) }

func testWebSocket(t *testing.T, mapped bool) {
	l := newLab(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		s := sha1.Sum([]byte(r.Header.Get("Sec-Websocket-Key") + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"))
		c, rw, _ := http.NewResponseController(w).Hijack()
		defer c.Close()
		fmt.Fprintf(c, "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: %s\r\n\r\n", base64.StdEncoding.EncodeToString(s[:]))
		c.Write([]byte{0x81, 2, 'h', 'i'})
		b := make([]byte, 11)
		io.ReadFull(rw, b)
		c.Write([]byte{0x88, 0})
	}), true, true, capture.DefaultLimits)
	host := "example.com"
	if mapped {
		host = "nowhere.test"
		l.e.Rules = new(rules.Set)
		if err := l.e.Rules.Replace([]rules.Rule{{On: true, Kind: rules.MapRemote, URL: host + "/*", To: "wss://example.com"}}); err != nil {
			t.Fatal(err)
		}
	}
	raw, err := net.Dial("tcp", l.e.Addr())
	if err != nil {
		t.Fatal(err)
	}
	io.WriteString(raw, "CONNECT "+host+":443 HTTP/1.1\r\nHost: "+host+":443\r\n\r\n")
	br := bufio.NewReader(raw)
	if _, err := http.ReadResponse(br, &http.Request{Method: "CONNECT"}); err != nil {
		t.Fatal(err)
	}
	c := tls.Client(raw, &tls.Config{RootCAs: l.pool, ServerName: host, NextProtos: []string{"http/1.1"}})
	io.WriteString(c, "GET /ws HTTP/1.1\r\nHost: "+host+"\r\nConnection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: AAAA\r\n\r\n")
	cbr := bufio.NewReader(c)
	if resp, err := http.ReadResponse(cbr, nil); err != nil || resp.StatusCode != 101 {
		t.Fatal(resp, err)
	}
	b := make([]byte, 4)
	if _, err := io.ReadFull(cbr, b); err != nil || string(b[2:]) != "hi" {
		t.Fatal(b, err)
	}
	mask, msg := []byte{1, 2, 3, 4}, []byte("hello")
	f := append([]byte{0x81, 0x80 | 5}, mask...)
	for i, ch := range msg {
		f = append(f, ch^mask[i&3])
	}
	for _, x := range f { // one byte at a time, to stress the frame tap
		c.Write([]byte{x})
	}
	if _, err := io.ReadFull(cbr, b[:2]); err != nil || b[0] != 0x88 {
		t.Fatal(b, err)
	}
	c.Close()
	rs := l.records(t)
	if len(rs) != 1 || rs[0].Kind != "websocket" || len(rs[0].Frames) != 3 {
		t.Fatalf("%+v", rs)
	}
	if got := body(t, l, rs[0].Req); got != "hello" {
		t.Errorf("client payload %q", got)
	}
}

// The client must see a proxy error, not a TLS error, when the server or the
// upstream proxy is unreachable.
func TestFailuresAreExplicit(t *testing.T) {
	l := newLab(t, http.NotFoundHandler(), false, true, capture.DefaultLimits)
	l.clash.ln.Close()
	_, err := l.client(false).Get("https://example.com/")
	if err == nil || !strings.Contains(err.Error(), "Bad Gateway") {
		t.Errorf("got %v", err)
	}
	l2 := newLab(t, http.NotFoundHandler(), false, false, capture.DefaultLimits)
	l2.e.Roots = x509.NewCertPool() // the server's certificate is not trusted
	resp, err := l2.client(false).Get(l2.srv.URL)
	if err != nil {
		t.Fatal(err)
	}
	b, _ := io.ReadAll(resp.Body)
	if resp.StatusCode != 502 || !strings.Contains(string(b), "certificate") {
		t.Errorf("%d %s", resp.StatusCode, b)
	}
}

func TestPinnedClientIsReported(t *testing.T) {
	l := newLab(t, http.NotFoundHandler(), false, false, capture.DefaultLimits)
	l.pool = x509.NewCertPool()
	if _, err := l.client(false).Get(l.srv.URL); err == nil {
		t.Fatal("expected a certificate error")
	}
	for i := 0; i < 200 && l.e.Store.Count() == 0; i++ {
		time.Sleep(10 * time.Millisecond) // the engine has yet to read the alert
	}
	rs := l.records(t)
	if len(rs) != 1 || !strings.Contains(rs[0].Error, "--passthrough") {
		t.Fatalf("%+v", rs)
	}
}

func TestPassthroughUsesUpstream(t *testing.T) {
	l := newLab(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { io.WriteString(w, "ok") }), false, true, capture.DefaultLimits)
	l.e.Passthrough = []string{"example.com"}
	l.pool.AddCert(l.srv.Certificate()) // the client now sees the real one
	resp, err := l.client(false).Get("https://example.com/")
	if err != nil {
		t.Fatal(err)
	}
	if resp.TLS.PeerCertificates[0].Issuer.CommonName == l.e.CA.Cert.Subject.CommonName {
		t.Error("was intercepted")
	}
	if l.clash.seen.Load() != 1 {
		t.Error("tunnel bypassed the upstream proxy")
	}
}

func TestLoop(t *testing.T) {
	l := newLab(t, http.NotFoundHandler(), false, true, capture.DefaultLimits)
	if err := l.e.CheckLoop(t.Context()); err != nil {
		t.Fatalf("false alarm: %v", err)
	}
	l.clash.loop.Store(l.e.Addr())
	if err := l.e.CheckLoop(t.Context()); err == nil || !strings.Contains(err.Error(), "loop") {
		t.Fatalf("loop not found: %v", err)
	}
	// Rules that loop only some hosts escape the probe, so live traffic is
	// checked too. TLS is caught when it first comes back.
	before := l.clash.seen.Load()
	resp, err := l.client(false).Get("https://example.com/")
	if err != nil {
		t.Fatal(err)
	}
	b, _ := io.ReadAll(resp.Body)
	if resp.StatusCode != 508 || !strings.Contains(string(b), "loop") {
		t.Errorf("%d %s", resp.StatusCode, b)
	}
	// CONNECT hops race ahead until the first ClientHello comes back.
	if n := l.clash.seen.Load() - before; n > maxSilent {
		t.Errorf("TLS loop took %d hops", n)
	}
	// A client that opens a tunnel and stays silent must not loop forever.
	time.Sleep(blockFor + 100*time.Millisecond)
	before = l.clash.seen.Load()
	c, err := net.Dial("tcp", l.e.Addr())
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	io.WriteString(c, "CONNECT example.com:443 HTTP/1.1\r\nHost: example.com:443\r\n\r\n")
	time.Sleep(1500 * time.Millisecond)
	if n := l.clash.seen.Load() - before; n > maxSilent+5 {
		t.Errorf("silent tunnel took %d hops", n)
	}
	resp, err = l.client(false).Get("http://example.com/")
	if err != nil {
		t.Fatal(err)
	}
	if resp.StatusCode != 508 {
		t.Errorf("cleartext loop: %d", resp.StatusCode)
	}
}

// A6: a large download is not buffered, even with a disk that cannot keep up.
func TestLargeDownload(t *testing.T) {
	size := int64(256 << 20)
	if os.Getenv("TAPIRA_BIG") != "" {
		size = 2 << 30
	}
	for _, h2 := range []bool{false, true} {
		l := newLab(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			w.Header().Set("Content-Length", fmt.Sprint(size))
			chunk := bytes.Repeat([]byte("x"), 1<<20)
			for n := int64(0); n < size; n += int64(len(chunk)) {
				if _, err := w.Write(chunk); err != nil {
					return
				}
			}
		}), h2, true, capture.DefaultLimits)
		l.e.Store.Delay = 5 * time.Millisecond
		runtime.GC()
		var before, m runtime.MemStats
		runtime.ReadMemStats(&before)
		resp, err := l.client(h2).Get("https://example.com/big")
		if err != nil {
			t.Fatal(err)
		}
		buf, got, peak := make([]byte, 256<<10), int64(0), uint64(0)
		for i := 0; ; i++ {
			n, err := resp.Body.Read(buf)
			got += int64(n)
			if i%2000 == 0 {
				runtime.ReadMemStats(&m)
				peak = max(peak, m.HeapInuse)
			}
			if err != nil {
				break
			}
		}
		if got != size {
			t.Fatalf("got %d of %d", got, size)
		}
		grow := int64(peak) - int64(before.HeapInuse)
		t.Logf("h2=%v heap grew %d MB", h2, grow>>20)
		if grow > 64<<20 {
			t.Errorf("heap grew by %d MB", grow>>20)
		}
	}
}

func TestParallel(t *testing.T) {
	l := newLab(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { io.WriteString(w, r.URL.Path) }), true, true, capture.DefaultLimits)
	var wg sync.WaitGroup
	for _, h2 := range []bool{false, true} {
		cl := l.client(h2)
		// macOS resets connections beyond the 128 that may wait to be accepted,
		// so the clients keep theirs instead of opening new ones all the time.
		cl.Transport.(*http.Transport).MaxIdleConnsPerHost = 20
		for i := range 20 {
			wg.Go(func() {
				for j := range 20 {
					p := fmt.Sprintf("/%d/%d", i, j)
					resp, err := cl.Get("https://example.com" + p)
					if err != nil {
						t.Error(err)
						return
					}
					b, _ := io.ReadAll(resp.Body)
					resp.Body.Close()
					if string(b) != p {
						t.Errorf("got %q want %q", b, p)
					}
				}
			})
		}
	}
	wg.Wait()
	n := 0
	for _, r := range l.records(t) {
		if r.Kind == "http" { // unused connections may add TLS events
			n++
		}
	}
	if n != 800 {
		t.Errorf("%d requests recorded", n)
	}
}

// Stopping while a client is still checking the certificate is not its refusal.
func TestStoppingIsNotARefusal(t *testing.T) {
	l := newLab(t, http.NotFoundHandler(), false, true, capture.DefaultLimits)
	cl := l.client(false)
	closed := make(chan struct{})
	cl.Transport.(*http.Transport).TLSClientConfig.VerifyConnection = func(tls.ConnectionState) error {
		go func() { l.e.Close(); close(closed) }()
		<-closed
		return nil
	}
	if _, err := cl.Get("https://example.com/"); err == nil {
		t.Error("the engine should be gone")
	}
	for _, r := range l.records(t) {
		if r.Kind == "event" {
			t.Errorf("recorded %q", r.Error)
		}
	}
}

func TestClientLeavingClosesServerSide(t *testing.T) {
	gone := make(chan struct{})
	l := newLab(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.(http.Flusher).Flush()
		<-r.Context().Done()
		close(gone)
	}), false, true, capture.DefaultLimits)
	ctx, cancel := context.WithCancel(t.Context())
	req, _ := http.NewRequestWithContext(ctx, "GET", "https://example.com/", nil)
	if _, err := l.client(false).Do(req); err != nil {
		t.Fatal(err)
	}
	cancel()
	select {
	case <-gone:
	case <-time.After(3 * time.Second):
		t.Fatal("server connection stayed open")
	}
}

// Every record names the program that made the request, over both protocols
// and also when it is read back from the disk.
func TestOrigin(t *testing.T) {
	if runtime.GOOS != "darwin" && runtime.GOOS != "windows" {
		t.Skip("not supported on this system")
	}
	for _, h2 := range []bool{false, true} {
		l := newLab(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {}), h2, true, capture.DefaultLimits)
		resp, err := l.client(h2).Get("https://example.com/")
		if err != nil {
			t.Fatal(err)
		}
		resp.Body.Close()
		l.e.Close()
		l.e.Store.Close()
		rs, err := capture.Read(l.e.Store.Dir)
		if err != nil || len(rs) != 1 {
			t.Fatal(rs, err)
		}
		if r := rs[0]; !strings.HasPrefix(r.App, "engine.test") || r.PID != os.Getpid() {
			t.Errorf("h2=%v: got %q %d", h2, r.App, r.PID)
		}
		apps := l.e.Store.Groups(capture.Filter{}).Apps
		if len(apps) != 1 || apps[0].Count != 1 || apps[0].Path == "" {
			t.Errorf("groups: %+v", apps)
		}
	}
}
