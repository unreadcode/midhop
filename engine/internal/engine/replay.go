package engine

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"time"

	"midhop/internal/capture"
	"midhop/internal/dial"
)

// Replay is a request to send again, perhaps changed.
type Replay struct {
	Method   string `json:"method"`
	URL      string `json:"url"`
	Header   string `json:"header"` // one field per line
	Body     string `json:"body"`
	Parts    []Part `json:"parts"`     // the body in pieces instead
	BodyFrom int64  `json:"body_from"` // use this record's request body, byte for byte
	HTTP1    bool   `json:"http1"`     // do not offer HTTP/2
}

// Part is a piece of a body: text, or what is in a file.
type Part struct {
	Text string `json:"text"`
	File string `json:"file"`
}

// partsReader reads one part after the other. A file is only open while it is
// read, and never in memory as a whole.
type partsReader struct {
	parts []Part
	now   io.ReadCloser
}

func openParts(parts []Part) (*partsReader, int64, error) {
	var size int64
	for _, p := range parts {
		if p.File == "" {
			size += int64(len(p.Text))
			continue
		}
		if !filepath.IsAbs(p.File) {
			return nil, 0, fmt.Errorf("%s: the path must be absolute", p.File)
		}
		info, err := os.Stat(p.File)
		if err != nil {
			return nil, 0, err
		}
		if !info.Mode().IsRegular() {
			return nil, 0, fmt.Errorf("%s is not a file", p.File)
		}
		f, err := os.Open(p.File) // tells now if it may not be read
		if err != nil {
			return nil, 0, err
		}
		f.Close()
		size += info.Size()
	}
	return &partsReader{parts: parts}, size, nil
}

func (r *partsReader) Read(b []byte) (int, error) {
	for {
		if r.now == nil {
			if len(r.parts) == 0 {
				return 0, io.EOF
			}
			p := r.parts[0]
			r.parts = r.parts[1:]
			if p.File == "" {
				r.now = io.NopCloser(strings.NewReader(p.Text))
			} else {
				f, err := os.Open(p.File)
				if err != nil {
					return 0, err
				}
				r.now = f
			}
		}
		n, err := r.now.Read(b)
		if err == io.EOF {
			r.now.Close()
			r.now, err = nil, nil
			if n == 0 {
				continue
			}
		}
		return n, err
	}
}

func (r *partsReader) Close() error {
	r.parts = nil
	if r.now != nil {
		r.now.Close()
		r.now = nil
	}
	return nil
}

// skipped fields are set anew for every message.
var skipped = map[string]bool{
	"Connection": true, "Content-Length": true, "Expect": true, "Http2-Settings": true, "Keep-Alive": true,
	"Proxy-Authorization": true, "Proxy-Connection": true, "Te": true, "Trailer": true, "Transfer-Encoding": true, "Upgrade": true,
}

func (r Replay) request(ctx context.Context, s *capture.Store) (*http.Request, error) {
	u, err := url.Parse(strings.TrimSpace(r.URL))
	if err != nil {
		return nil, err
	}
	web := map[string]string{"http": "http", "https": "https", "ws": "http", "wss": "https"}[u.Scheme]
	if web == "" || u.Host == "" {
		return nil, errors.New("the address must start with http://, https://, ws:// or wss://")
	}
	socket := web != u.Scheme
	if u.Scheme = web; socket { // which has no other method, and no body
		r.Method, r.Body, r.Parts, r.BodyFrom = http.MethodGet, "", nil, 0
	}
	var body io.Reader = strings.NewReader(r.Body)
	size, plain := int64(len(r.Body)), false
	if len(r.Parts) > 0 {
		if body, size, err = openParts(r.Parts); err != nil {
			return nil, err
		}
	}
	if r.BodyFrom > 0 {
		rec, done, err := s.Get(r.BodyFrom)
		if err != nil {
			return nil, err
		}
		if !done || rec.Req.Truncated != "" || rec.Req.Stored != rec.Req.Size {
			return nil, errors.New("the original body was not kept completely, so it cannot be sent again")
		}
		body, size, plain = rec.Req.Open(s.Dir), rec.Req.Size, rec.Req.Plain
	}
	if size == 0 {
		body = http.NoBody
	}
	req, err := http.NewRequestWithContext(ctx, r.Method, u.String(), body)
	if err != nil {
		return nil, err
	}
	req.ContentLength = size
	req.Header["User-Agent"] = nil // unless given, send none
	for line := range strings.Lines(r.Header) {
		line = strings.TrimRight(line, "\r\n")
		if strings.TrimSpace(line) == "" || line[0] == ':' { // ":path" and the like
			continue
		}
		name, value, ok := strings.Cut(line, ":")
		if !ok {
			return nil, fmt.Errorf("%q is not a header", line)
		}
		name, value = http.CanonicalHeaderKey(strings.TrimSpace(name)), strings.TrimSpace(value)
		switch {
		case name == "Host":
			req.Host = value
		case skipped[name] || plain && name == "Content-Encoding":
		case name == "User-Agent":
			req.Header.Set(name, value)
		default:
			req.Header.Add(name, value)
		}
	}
	if socket {
		asSocket(req)
	}
	return req, nil
}

// Replay sends a request through this engine's own proxy, so that it takes
// the usual way out, meets the rules and is captured like any other. It
// returns the ID of the new record, usually before the response is complete.
// An address with ws:// or wss:// opens a WebSocket, which stays open for
// SendMessage and CloseSocket. It is given up if asked ends before its ID is
// known, which takes as long as the server needs to be reached.
func (e *Engine) Replay(asked context.Context, r Replay) (int64, error) {
	if !e.enter() {
		return 0, errors.New("the engine is stopping")
	}
	ctx, cancel := context.WithCancel(context.Background())
	var client atomic.Value
	req, err := r.request(ctx, e.Store)
	if err != nil {
		cancel()
		e.wg.Done()
		return 0, err
	}
	if req.URL.Scheme == "https" && dial.Match(e.passthrough(), req.URL.Hostname()) {
		cancel()
		e.wg.Done()
		return 0, fmt.Errorf("%s is set not to be decrypted, so its requests cannot be sent from here", req.URL.Hostname())
	}
	var sock *socket
	if req.Header.Get("Upgrade") != "" { // which only asSocket sets
		sock, r.HTTP1 = &socket{cancel: cancel}, true
		defer context.AfterFunc(asked, func() { sock.giveUp() })()
	}
	roots := x509.NewCertPool()
	roots.AddCert(e.CA.Cert)
	var p http.Protocols
	p.SetHTTP1(true)
	p.SetHTTP2(!r.HTTP1)
	tr := &http.Transport{
		// Only ever reaches this engine, which sees the near end as its client.
		DialContext: func(ctx context.Context, network, addr string) (net.Conn, error) {
			c, err := new(net.Dialer).DialContext(ctx, network, addr)
			if err == nil {
				e.replayed.Store(c.LocalAddr().String(), true) // before anything is sent
				if sock != nil {
					sock.conn = c
				}
				client.Store(c.LocalAddr().String())
			}
			return c, err
		},
		Proxy:              http.ProxyURL(&url.URL{Scheme: "http", Host: e.ClientAddr()}),
		TLSClientConfig:    &tls.Config{RootCAs: roots},
		Protocols:          &p,
		DisableCompression: true,
	}
	before := e.Store.Count()
	done := make(chan error, 1)
	go func() {
		defer e.wg.Done()
		defer cancel()
		defer tr.CloseIdleConnections()
		if sock != nil {
			defer e.forget(sock)
		}
		defer func() {
			if addr := client.Load(); addr != nil {
				e.replayed.Delete(addr)
			}
		}()
		resp, err := tr.RoundTrip(req) // unlike a Client, it follows no redirect
		done <- err
		if err == nil {
			if body, ok := resp.Body.(io.ReadWriteCloser); ok && sock != nil && resp.StatusCode == http.StatusSwitchingProtocols {
				e.follow(sock, body)
				return
			}
			_, _ = io.Copy(io.Discard, resp.Body)
			resp.Body.Close()
		}
	}()
	tick := time.NewTicker(2 * time.Millisecond)
	defer tick.Stop()
	for ended := false; ; {
		if addr, _ := client.Load().(string); addr != "" {
			if id := e.Store.Find(int64(before), addr); id > 0 {
				if sock != nil {
					e.keep(id, sock)
					if asked.Err() != nil { // nobody will hear of it
						_ = e.CloseSocket(id)
					}
				}
				return id, nil
			}
		}
		if ended {
			return 0, err
		}
		select {
		case err = <-done:
			if err == nil {
				err = errors.New("the request was sent but not captured")
			}
			ended = true
		case <-tick.C:
		}
	}
}
