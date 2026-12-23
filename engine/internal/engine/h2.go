package engine

import (
	"context"
	"crypto/tls"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/http/httptrace"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"time"

	"shunt/internal/capture"
	"shunt/internal/proc"
	"shunt/internal/rules"
)

// HTTP/2 framing, flow control and HPACK come entirely from net/http, which
// embeds golang.org/x/net/http2. The price is that header order is not kept.

type h2conn struct {
	tr     *http.Transport
	addr   string
	client string
	origin *proc.Origin
	closed chan struct{}
	once   sync.Once
}

type ctxKey struct{}

func (e *Engine) startH2() {
	var p http.Protocols
	p.SetHTTP2(true)
	e.h2ln = &chanListener{ch: make(chan net.Conn), done: make(chan struct{}), addr: e.ln.Addr()}
	var infos sync.Map
	e.h2ln.infos = &infos
	e.h2srv = &http.Server{
		Handler:   http.HandlerFunc(e.handleH2),
		Protocols: &p,
		ErrorLog:  log.New(io.Discard, "", 0),
		ConnContext: func(ctx context.Context, c net.Conn) context.Context {
			v, _ := infos.Load(c)
			return context.WithValue(ctx, ctxKey{}, v)
		},
		ConnState: func(c net.Conn, st http.ConnState) {
			if st == http.StateClosed || st == http.StateHijacked {
				if v, ok := infos.LoadAndDelete(c); ok {
					hc := v.(*h2conn)
					hc.once.Do(func() { close(hc.closed) })
				}
			}
		},
	}
	go func() { _ = e.h2srv.Serve(e.h2ln) }()
}

// chanListener hands finished TLS connections to the HTTP/2 server.
type chanListener struct {
	ch    chan net.Conn
	done  chan struct{}
	once  sync.Once
	addr  net.Addr
	infos *sync.Map
}

func (l *chanListener) Accept() (net.Conn, error) {
	select {
	case c := <-l.ch:
		return c, nil
	case <-l.done:
		return nil, net.ErrClosed
	}
}
func (l *chanListener) Close() error   { l.once.Do(func() { close(l.done) }); return nil }
func (l *chanListener) Addr() net.Addr { return l.addr }

func (s *session) serveH2(down, up *tls.Conn, name, addr string, alpn []string) {
	var p http.Protocols
	p.SetHTTP2(true)
	first := make(chan net.Conn, 1)
	first <- up
	opened := time.Now()
	tr := &http.Transport{
		Protocols:          &p,
		DisableCompression: true,
		DialTLSContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
			select {
			case c := <-first:
				// Servers do not wait long for the first request, which may
				// have been held here.
				if time.Since(opened) < time.Second {
					return c, nil
				}
				c.Close()
			default:
			}
			c, err := s.e.Dialer.Dial(ctx, addr)
			if err != nil {
				return nil, err
			}
			t, err := s.e.handshake(c, name, []string{"h2"})
			if err != nil {
				c.Close()
				return nil, err
			}
			return t, nil
		},
	}
	defer tr.CloseIdleConnections()
	hc := &h2conn{tr: tr, addr: addr, client: s.client, origin: s.origin, closed: make(chan struct{})}
	s.e.h2ln.infos.Store(net.Conn(down), hc)
	select {
	case s.e.h2ln.ch <- down:
		<-hc.closed
	case <-s.e.h2ln.done:
		down.Close()
	}
}

// noteServer records where a request is sent to.
func (e *Engine) noteServer(tx *capture.Tx, addr string, c net.Conn) {
	up := e.Dialer.Route(addr)
	tx.Edit(func(r *capture.Record) {
		if up != nil {
			r.Server, r.Via = "", up.Host
		} else {
			r.Server, r.Via = c.RemoteAddr().String(), ""
		}
	})
}

func pseudo(lines ...string) string { return strings.Join(lines, "\r\n") + "\r\n" }

func (e *Engine) handleH2(w http.ResponseWriter, r *http.Request) {
	// The server does not wait for its handlers when it is closed.
	if !e.enter() {
		panic(http.ErrAbortHandler)
	}
	defer e.wg.Done()
	hc, _ := r.Context().Value(ctxKey{}).(*h2conn)
	if hc == nil {
		http.Error(w, "no connection state", http.StatusInternalServerError)
		return
	}
	full := "https://" + r.Host + r.URL.RequestURI()
	tx := e.begin("http", hc.client, r.Method, full).From(hc.origin)
	hit := e.match(r.Method, full)
	noteRules(tx, hit)
	out := r.Clone(r.Context())
	editFields(out.Header, wants(hit.Req, r.Header.Get("Accept-Encoding"), hit))
	host := r.Host
	if v := out.Header.Get("Host"); v != "" { // only a rule puts it there
		host = v
		out.Header.Del("Host")
	}
	note := func(path string) {
		tx.Edit(func(rec *capture.Record) {
			rec.Proto, rec.Method = "HTTP/2.0", out.Method
			rec.ReqHeader = pseudo(":method: "+out.Method, ":scheme: https", ":authority: "+host, ":path: "+path) + headerText(out.Header)
		})
	}
	note(r.URL.RequestURI())
	if !e.delay(hit.Slow, r.Context().Done()) {
		tx.End(errors.New("client cancelled"))
		panic(http.ErrAbortHandler)
	}
	if hit.Block != nil {
		e.answerBlockedH2(w, r, hit, tx)
		return
	}
	if hit.Local != nil {
		e.answerLocalH2(w, r, hit, tx)
		return
	}
	out.Trailer = r.Trailer // filled in once the body has been read
	if len(hit.ReqBody) > 0 || hit.HoldReq != nil {
		sent := hit.To
		mapped := sent != ""
		if sent == "" {
			sent = full
		}
		m := &message{method: r.Method, url: sent, header: headerText(out.Header)}
		body, changed, err := e.revise(tx, m, r.ContentLength, r.Body, hit.ReqBody, hit.HoldReq, r.Context().Done)
		if err != nil {
			tx.End(err)
			panic(http.ErrAbortHandler)
		}
		r.Body = swap(r.Body, body)
		if changed {
			u, err := url.Parse(m.url)
			if err != nil {
				tx.End(err)
				panic(http.ErrAbortHandler)
			}
			out.Method, out.Header, out.Trailer = m.method, fields(m.header), nil
			r.ContentLength, out.ContentLength = int64(len(m.body)), int64(len(m.body))
			if m.url != sent {
				if mapped || !sameServer(m.url, sent) {
					hit.To = m.url
				} else { // the tunnel may lead elsewhere than the name
					out.URL = u
				}
				if !sameServer(m.url, sent) {
					host = u.Host
				}
				tx.Edit(func(rec *capture.Record) { rec.SentTo = m.url })
			}
			if v := out.Header.Get("Host"); v != "" {
				host = v
				out.Header.Del("Host")
			}
			note(u.RequestURI())
		}
	}
	out.RequestURI = ""
	out.URL.Scheme, out.URL.Host = "https", hc.addr
	tr := hc.tr
	if hit.To != "" {
		u, err := url.Parse(hit.To)
		if err != nil {
			tx.End(err)
			panic(http.ErrAbortHandler)
		}
		out.URL, tr = u, e.remote
	}
	out.Host = host
	if r.ContentLength == 0 {
		out.Body = nil
	} else {
		out.Body = struct {
			io.Reader
			io.Closer
		}{io.TeeReader(r.Body, tx.ReqBody()), r.Body}
	}
	if _, ok := out.Header["User-Agent"]; !ok {
		out.Header["User-Agent"] = nil // stop net/http from adding its own
	}
	addr := out.URL.Host
	if out.URL.Port() == "" {
		addr = net.JoinHostPort(out.URL.Hostname(), out.URL.Scheme) // only the host matters
	}
	out = out.WithContext(httptrace.WithClientTrace(out.Context(), &httptrace.ClientTrace{
		GotConn: func(c httptrace.GotConnInfo) { e.noteServer(tx, addr, c.Conn) },
	}))
	resp, err := tr.RoundTrip(out)
	if err != nil {
		if r.Context().Err() != nil {
			err = fmt.Errorf("client cancelled: %w", err)
		}
		tx.Edit(func(rec *capture.Record) { rec.Status = dialCode(err) })
		tx.End(err)
		if strings.HasPrefix(r.Header.Get("Content-Type"), "application/grpc") {
			panic(http.ErrAbortHandler) // a reset, which gRPC reports as such
		}
		w.Header().Set("X-Proxy-Error", "shunt")
		http.Error(w, err.Error(), dialCode(err))
		return
	}
	defer resp.Body.Close()
	dropConnectionFields(resp.Header)
	editFields(resp.Header, hit.Resp)
	h := w.Header()
	for k, v := range resp.Header {
		h[k] = v
	}
	inventNothing(h)
	tx.Edit(func(rec *capture.Record) {
		rec.Status, rec.FirstByte = resp.StatusCode, tx.Since()
		rec.RespHeader = pseudo(fmt.Sprintf(":status: %d", resp.StatusCode)) + headerText(resp.Header)
	})
	if len(hit.RespBody) > 0 || hit.HoldResp != nil {
		m := &message{response: true, method: r.Method, url: full, status: resp.StatusCode, header: headerText(resp.Header),
			bodyless: r.Method == http.MethodHead || noContent(resp.StatusCode)}
		body, changed, err := e.revise(tx, m, resp.ContentLength, resp.Body, hit.RespBody, hit.HoldResp, r.Context().Done)
		if err != nil {
			tx.End(err)
			panic(http.ErrAbortHandler)
		}
		resp.Body = swap(resp.Body, body)
		if changed {
			length := h["Content-Length"]
			clear(h)
			for k, v := range fields(m.header) {
				h[k] = v
			}
			if resp.Body == http.NoBody {
				resp.Body = io.NopCloser(body) // the user may have given it one
			}
			if !m.bodyless {
				length = []string{strconv.Itoa(len(m.body))}
			} else if noContent(m.status) {
				length = nil
			}
			if length != nil {
				h["Content-Length"] = length
			}
			resp.StatusCode, resp.ContentLength, resp.Trailer = m.status, int64(len(m.body)), nil
			tx.Edit(func(rec *capture.Record) {
				rec.Status = m.status
				rec.RespHeader = pseudo(fmt.Sprintf(":status: %d", m.status)) + headerText(h)
			})
			inventNothing(h)
		}
	}
	w.WriteHeader(resp.StatusCode)
	// A response that ends with its headers (gRPC "trailers-only") must stay
	// that way, so it is not flushed separately.
	if resp.Body != http.NoBody && resp.ContentLength != 0 {
		rc := http.NewResponseController(w)
		if err = rc.Flush(); err == nil {
			err = stream(w, rc.Flush, e.slowed(hit.Slow, resp.Body), tx.RespBody())
		}
	}
	if err != nil {
		tx.End(err)
		if !errors.Is(err, context.Canceled) {
			e.Log.Printf("h2 stream %s: %v", hc.addr, err)
		}
		panic(http.ErrAbortHandler)
	}
	if len(resp.Trailer) > 0 {
		tx.Edit(func(rec *capture.Record) { rec.RespTrail = headerText(resp.Trailer) })
		for k, v := range resp.Trailer {
			h[http.TrailerPrefix+k] = v
		}
	}
	tx.End(nil)
}

// dropConnectionFields removes what only concerns an HTTP/1 connection.
// HTTP/2 clients reject a response with such fields.
func dropConnectionFields(h http.Header) {
	for _, v := range h["Connection"] {
		for name := range strings.SplitSeq(v, ",") {
			h.Del(strings.TrimSpace(name))
		}
	}
	for _, name := range []string{"Connection", "Keep-Alive", "Proxy-Connection", "Transfer-Encoding", "Upgrade"} {
		h.Del(name)
	}
}

// inventNothing keeps net/http from adding fields that were not sent.
func inventNothing(h http.Header) {
	for _, k := range []string{"Date", "Content-Type"} {
		if _, ok := h[k]; !ok {
			h[k] = nil
		}
	}
}

func (e *Engine) answerBlockedH2(w http.ResponseWriter, r *http.Request, hit rules.Hit, tx *capture.Tx) {
	code := hit.Block.Status
	if code == 0 {
		tx.End(errBlocked)
		panic(http.ErrAbortHandler)
	}
	if _, err := io.Copy(tx.ReqBody(), r.Body); err != nil {
		tx.End(err)
		panic(http.ErrAbortHandler)
	}
	text, h := blockedText(hit.Block), w.Header()
	h.Set("Content-Type", "text/plain; charset=utf-8")
	h.Set("Content-Length", strconv.Itoa(len(text)))
	h.Set("Cache-Control", "no-store")
	editFields(h, hit.Resp)
	tx.Edit(func(rec *capture.Record) {
		rec.Status, rec.FirstByte = code, tx.Since()
		rec.RespHeader = pseudo(fmt.Sprintf(":status: %d", code)) + headerText(h)
	})
	inventNothing(h)
	w.WriteHeader(code)
	if r.Method != http.MethodHead {
		_, _ = io.WriteString(w, text)
		_, _ = io.WriteString(tx.RespBody(), text)
	}
	tx.End(errBlocked)
}

// startRemote prepares the way to servers that a rule names in place of the
// one the client asked for. They need not speak the client's protocol.
func (e *Engine) startRemote() {
	var p http.Protocols
	p.SetHTTP1(true)
	p.SetHTTP2(true)
	e.remote = &http.Transport{
		Protocols:          &p,
		DisableCompression: true,
		IdleConnTimeout:    30 * time.Second,
		DialContext:        func(ctx context.Context, _, addr string) (net.Conn, error) { return e.Dialer.Dial(ctx, addr) },
		DialTLSContext: func(ctx context.Context, _, addr string) (net.Conn, error) {
			c, err := e.Dialer.Dial(ctx, addr)
			if err != nil {
				return nil, err
			}
			host, _, _ := net.SplitHostPort(addr)
			t, err := e.handshake(c, host, []string{"h2", "http/1.1"})
			if err != nil {
				c.Close()
				return nil, err
			}
			return t, nil
		},
	}
}

func (e *Engine) answerLocalH2(w http.ResponseWriter, r *http.Request, hit rules.Hit, tx *capture.Tx) {
	if _, err := io.Copy(tx.ReqBody(), r.Body); err != nil {
		tx.End(err)
		panic(http.ErrAbortHandler)
	}
	l, lerr := e.openLocal(hit.Local, hit.Slow)
	defer l.Close()
	h := w.Header()
	h.Set("Content-Type", l.mime)
	h.Set("Content-Length", strconv.FormatInt(l.size, 10))
	h.Set("Cache-Control", "no-store")
	editFields(h, hit.Resp)
	tx.Edit(func(rec *capture.Record) {
		rec.Status, rec.FirstByte = l.status, tx.Since()
		rec.RespHeader = pseudo(fmt.Sprintf(":status: %d", l.status)) + headerText(h)
	})
	inventNothing(h)
	w.WriteHeader(l.status)
	if r.Method != http.MethodHead {
		if err := l.send(w, http.NewResponseController(w).Flush, tx); err != nil {
			tx.End(err)
			panic(http.ErrAbortHandler)
		}
	}
	tx.End(lerr)
}
