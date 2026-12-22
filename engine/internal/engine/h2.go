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
	"strconv"
	"strings"
	"sync"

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
	tr := &http.Transport{
		Protocols:          &p,
		DisableCompression: true,
		DialTLSContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
			select {
			case c := <-first:
				return c, nil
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
	tx := e.Store.Begin("http", hc.client, r.Method, full).From(hc.origin)
	hit := e.Rules.Match(r.Method, full)
	noteRules(tx, hit)
	out := r.Clone(r.Context())
	editFields(out.Header, hit.Req)
	host := r.Host
	if v := out.Header.Get("Host"); v != "" { // only a rule puts it there
		host = v
		out.Header.Del("Host")
	}
	tx.Edit(func(rec *capture.Record) {
		rec.Proto = "HTTP/2.0"
		rec.ReqHeader = pseudo(":method: "+r.Method, ":scheme: https", ":authority: "+host, ":path: "+r.URL.RequestURI()) + headerText(out.Header)
	})
	if hit.Local != nil {
		e.answerLocalH2(w, r, hit, tx)
		return
	}
	out.RequestURI = ""
	out.URL.Scheme, out.URL.Host = "https", hc.addr
	out.Host = host
	out.Trailer = r.Trailer // filled in once the body has been read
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
	resp, err := hc.tr.RoundTrip(out)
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
	w.WriteHeader(resp.StatusCode)
	// A response that ends with its headers (gRPC "trailers-only") must stay
	// that way, so it is not flushed separately.
	if resp.Body != http.NoBody && resp.ContentLength != 0 {
		rc := http.NewResponseController(w)
		if err = rc.Flush(); err == nil {
			err = stream(w, rc.Flush, resp.Body, tx.RespBody())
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

// inventNothing keeps net/http from adding fields that were not sent.
func inventNothing(h http.Header) {
	for _, k := range []string{"Date", "Content-Type"} {
		if _, ok := h[k]; !ok {
			h[k] = nil
		}
	}
}

func (e *Engine) answerLocalH2(w http.ResponseWriter, r *http.Request, hit rules.Hit, tx *capture.Tx) {
	if _, err := io.Copy(tx.ReqBody(), r.Body); err != nil {
		tx.End(err)
		panic(http.ErrAbortHandler)
	}
	l, lerr := openLocal(hit.Local)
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
