package engine

import (
	"bufio"
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httputil"
	"net/url"
	"strings"
	"sync"
	"time"

	"midhop/internal/capture"
	"midhop/internal/proc"
	"midhop/internal/rules"
)

// session is one client connection speaking HTTP/1. The standard library
// decides where messages begin and end; the header bytes are only peeked at,
// so they can be shown and forwarded in their original order and case.
type session struct {
	e      *Engine
	conn   net.Conn
	br     *bufio.Reader
	client string
	origin *proc.Origin
	link   *capture.Link

	// Set inside a CONNECT tunnel; empty for a plain proxy connection.
	scheme, addr, sni string
	alpn              []string

	// The server behind a port that stands for it, see Reverse, and the address
	// that the client has for it.
	base *url.URL
	here string

	up     net.Conn
	upBR   *bufio.Reader
	upTo   target
	reused bool
	watch  *clientWatch
}

// clientWatch waits for the client to send more or to go away.
type clientWatch struct {
	done chan struct{} // it has ended
	gone chan struct{} // the client went away
	mu   sync.Mutex
	up   net.Conn
	left bool
}

// attach names the server connection to close when the client leaves.
func (w *clientWatch) attach(up net.Conn) {
	w.mu.Lock()
	defer w.mu.Unlock()
	if w.up = up; w.left {
		up.Close()
	}
}

// target is where requests go: what to connect to and whom to greet there.
type target struct{ scheme, addr, sni string }

func (s *session) begin(kind, method, url string) *capture.Tx {
	tx := s.e.begin(kind, s.client, method, url).From(s.origin)
	tx.Edit(func(r *capture.Record) { r.Link = s.link })
	return tx
}

// watchClient starts to look out for the client while a message is pending.
// It only peeks, so a following request is not lost.
func (s *session) watchClient() *clientWatch {
	if s.watch != nil {
		return s.watch
	}
	w := &clientWatch{done: make(chan struct{}), gone: make(chan struct{})}
	s.watch = w
	go func() {
		defer close(w.done)
		if _, err := s.br.Peek(1); err != nil {
			w.mu.Lock()
			defer w.mu.Unlock()
			w.left = true
			close(w.gone)
			if w.up != nil {
				w.up.Close()
			}
		}
	}()
	return w
}

// upAlive checks an idle server connection before a request whose body could
// not be sent twice.
func (s *session) upAlive() bool {
	_ = s.up.SetReadDeadline(time.Now().Add(time.Millisecond))
	_, err := s.upBR.Peek(1)
	_ = s.up.SetReadDeadline(time.Time{})
	var ne net.Error
	return errors.As(err, &ne) && ne.Timeout()
}

func (s *session) setUp(c net.Conn, to target) {
	s.up, s.upBR, s.upTo, s.reused = c, bufio.NewReaderSize(c, maxHeader), to, false
}

func (s *session) closeUp() {
	if s.up != nil {
		if s.base != nil {
			s.e.fromReverse.Delete(s.up.LocalAddr().String())
		}
		s.e.untrack(s.up)
		s.up = nil
	}
}

func (s *session) dialUp(to target) error {
	s.closeUp()
	c, err := s.e.Dialer.Dial(context.Background(), to.addr)
	if err != nil {
		return err
	}
	if to.scheme == "https" {
		t, err := s.e.handshake(c, to.sni, without(s.alpn, "h2"))
		if err != nil {
			c.Close()
			return err
		}
		c = t
	}
	if !s.e.track(c) {
		c.Close()
		return net.ErrClosed
	}
	if s.base != nil {
		s.e.fromReverse.Store(c.LocalAddr().String(), true)
	}
	s.setUp(c, to)
	return nil
}

func without(in []string, drop string) (out []string) {
	for _, v := range in {
		if v != drop {
			out = append(out, v)
		}
	}
	return out
}

var errHeaderTooLarge = errors.New("header exceeds 64 KiB")

// peekHeader returns a copy of the next header block without consuming it.
func peekHeader(br *bufio.Reader) ([]byte, error) {
	for seen := 0; ; {
		if _, err := br.Peek(seen + 1); err != nil {
			if errors.Is(err, bufio.ErrBufferFull) {
				return nil, errHeaderTooLarge
			}
			if seen > 0 && errors.Is(err, io.EOF) {
				err = io.ErrUnexpectedEOF
			}
			return nil, err
		}
		n := br.Buffered()
		b, _ := br.Peek(n)
		from := max(seen-3, 0)
		end := -1
		if i := bytes.Index(b[from:], []byte("\r\n\r\n")); i >= 0 {
			end = from + i + 4
		}
		if i := bytes.Index(b[from:], []byte("\n\n")); i >= 0 && (end < 0 || from+i+2 < end) {
			end = from + i + 2
		}
		if end >= 0 {
			return append([]byte(nil), b[:end]...), nil
		}
		seen = n
	}
}

// rewriteHeader replaces the start line (if start is set) and removes the
// named fields. Everything else keeps its bytes, order and case.
func rewriteHeader(raw []byte, start string, drop ...string) []byte {
	out := make([]byte, 0, len(raw)+32)
	skipping := false
	for i, line := range bytes.SplitAfter(raw, []byte("\n")) {
		if i == 0 {
			if start != "" {
				out = append(append(out, start...), "\r\n"...)
			} else {
				out = append(out, line...)
			}
			continue
		}
		if len(line) > 0 && (line[0] == ' ' || line[0] == '\t') { // folded value
			if !skipping {
				out = append(out, line...)
			}
			continue
		}
		skipping = false
		if name, _, ok := bytes.Cut(line, []byte(":")); ok {
			for _, d := range drop {
				skipping = skipping || strings.EqualFold(string(bytes.TrimSpace(name)), d)
			}
		}
		if !skipping {
			out = append(out, line...)
		}
	}
	return out
}

func (s *session) serveH1() {
	for {
		if s.watch != nil {
			<-s.watch.done
			s.watch = nil
		}
		raw, err := peekHeader(s.br)
		if err != nil {
			if errors.Is(err, errHeaderTooLarge) {
				reply(s.conn, http.StatusRequestHeaderFieldsTooLarge, err.Error())
			}
			return
		}
		req, err := http.ReadRequest(s.br)
		if err != nil {
			reply(s.conn, http.StatusBadRequest, err.Error())
			return
		}
		if req.Method == http.MethodConnect && s.base != nil {
			reply(s.conn, http.StatusMethodNotAllowed, "this port stands for "+s.base.String()+" and is no proxy")
			return
		}
		if req.Method == http.MethodConnect && s.scheme == "" {
			s.connect(req)
			return
		}
		if !s.exchange(raw, req) {
			return
		}
	}
}

// withPort returns the host and port to connect to.
func withPort(u *url.URL) string {
	port := u.Port()
	if port == "" {
		port = "80"
		if u.Scheme == "https" {
			port = "443"
		}
	}
	return net.JoinHostPort(u.Hostname(), port)
}

func chunked(te []string) bool { return len(te) > 0 && te[0] == "chunked" }

// exchange forwards one request and its response. It reports whether the
// client connection can carry another request.
func (s *session) exchange(raw []byte, req *http.Request) bool {
	to, full, start := target{s.scheme, s.addr, s.sni}, "", ""
	if s.base != nil {
		if _, own := s.e.fromReverse.Load(s.client); own {
			reply(s.conn, http.StatusLoopDetected, "this port leads back to itself")
			return false
		}
		var path string
		raw, path = s.forServer(raw, req)
		to = target{s.base.Scheme, withPort(s.base), s.base.Hostname()}
		full = s.base.Scheme + "://" + s.base.Host + path
		start = req.Method + " " + path + " " + req.Proto
	} else if s.scheme == "" {
		if !req.URL.IsAbs() {
			if req.URL.Path == PingPath {
				fmt.Fprintf(s.conn, "HTTP/1.1 200 OK\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s", len(s.e.ID), s.e.ID)
				return false
			}
			if !s.welcome(req) {
				reply(s.conn, http.StatusBadRequest, "this is an HTTP proxy")
			}
			return false
		}
		s.note(func(d *Device) {
			d.Proxied = true
			if d.Name == "" {
				d.Name = deviceName(req.UserAgent())
			}
		})
		// A device that already uses the proxy asks through it.
		if req.URL.Scheme == "http" && withPort(req.URL) == s.conn.LocalAddr().String() && s.welcome(req) {
			return false
		}
		if req.URL.Scheme != "http" && req.URL.Scheme != "ws" {
			reply(s.conn, http.StatusBadRequest, "unsupported scheme "+req.URL.Scheme)
			return false
		}
		to.scheme, to.addr = "http", withPort(req.URL)
		full = req.URL.String()
		start = req.Method + " " + req.URL.RequestURI() + " " + req.Proto
		if s.e.isProbe(req.URL.Hostname()) {
			reply(s.conn, http.StatusLoopDetected, "loop probe")
			return false
		}
	} else {
		full = s.scheme + "://" + req.Host + req.URL.RequestURI()
	}
	tx := s.begin("http", req.Method, full)
	hit := s.e.match(req.Method, full)
	noteRules(tx, hit)
	raw = editHeader(raw, wants(hit.Req, req.Header.Get("Accept-Encoding"), hit))
	tx.Edit(func(r *capture.Record) { r.Proto, r.ReqHeader = req.Proto, string(raw) })

	bare := (req.Body == nil || req.Body == http.NoBody) && req.Header.Get("Upgrade") == ""
	waited := hit.HoldReq != nil
	var gone <-chan struct{}
	if hit.Slow != nil && hit.Slow.Delay > 0 {
		if waited = true; bare {
			gone = s.watchClient().gone
		}
	}
	if !s.e.delay(hit.Slow, gone) {
		tx.End(net.ErrClosed)
		return false
	}
	if hit.Block != nil {
		s.answerBlocked(req, hit, tx)
		return false
	}
	if hit.Local != nil {
		return s.answerLocal(req, hit, tx)
	}

	if hit.To != "" {
		u, err := url.Parse(hit.To)
		if err != nil {
			tx.End(err)
			reply(s.conn, http.StatusBadGateway, err.Error())
			return false
		}
		to = target{u.Scheme, withPort(u), u.Hostname()}
		start = req.Method + " " + u.RequestURI() + " " + req.Proto
	}

	drop := []string{"Proxy-Connection", "Proxy-Authorization"}
	if len(hit.ReqBody) > 0 || hit.HoldReq != nil {
		drop = append(drop, "Expect") // answered here, by reading the body
		sent := hit.To
		if sent == "" {
			sent = full
		}
		m := &message{method: req.Method, url: sent, header: string(raw[bytes.IndexByte(raw, '\n')+1:])}
		changed, err := s.reviseRequest(req, m, hit, tx)
		if err != nil {
			tx.End(err)
			return false
		}
		if changed {
			u, err := url.Parse(m.url)
			if err != nil {
				tx.End(err)
				return false
			}
			if m.url != sent {
				m.moveHost(sent)
				if !sameServer(m.url, sent) { // else the tunnel may lead elsewhere than the name
					to = target{u.Scheme, withPort(u), u.Hostname()}
				}
				hit.To = m.url
			}
			req.Method, start = m.method, m.method+" "+u.RequestURI()+" "+req.Proto
			raw = m.rebuild(start, raw)
			tx.Edit(func(r *capture.Record) { r.Method, r.ReqHeader, r.SentTo = m.method, string(raw), hit.To })
		}
	}
	if chunked(req.TransferEncoding) {
		drop = append(drop, "Content-Length") // never forward both framings
	}
	head := rewriteHeader(raw, start, drop...)
	hasBody := req.Body != nil && req.Body != http.NoBody

	if s.scheme == "http" || s.base != nil && to.scheme == "http" || hit.To != "" && to.scheme == "http" {
		end, err := s.e.loop.begin(head, maxSameHead)
		if err != nil {
			reply(s.conn, dialCode(err), err.Error())
			tx.End(err)
			return false
		}
		defer end()
	}

	var (
		respRaw  []byte
		err      error
		sent     chan error
		connErr  bool
		attempts = 0
	)
	// The server may have given up on a connection that waited here.
	s.reused = s.reused || waited
	for {
		if s.up == nil || s.upTo != to || (s.reused && hasBody && !s.upAlive()) {
			if err = s.dialUp(to); err != nil {
				connErr = true
				noteFailure(tx, err)
				break
			}
		}
		reused := s.reused
		s.reused = true
		s.e.noteServer(tx, s.link, to.addr, s.up)
		_, err = s.up.Write(head)
		if err == nil {
			if sent == nil {
				sent = make(chan error, 1)
				if hasBody {
					go s.sendBody(s.up, req, tx, sent)
				} else {
					sent <- nil
				}
			}
			if (!hasBody || s.watch != nil) && req.Header.Get("Upgrade") == "" {
				s.watchClient().attach(s.up)
			}
			respRaw, err = peekHeader(s.upBR)
		}
		// The server may have closed an idle connection. Retrying is safe when
		// it was reused, nothing came back, and no body was consumed.
		if err != nil && reused && !hasBody && attempts == 0 && !errors.Is(err, errHeaderTooLarge) && !errors.Is(err, io.ErrUnexpectedEOF) {
			attempts++
			s.closeUp()
			continue
		}
		break
	}
	fail := func(err error, answered bool) bool {
		if !answered {
			tx.Edit(func(r *capture.Record) { r.Status = dialCode(err) })
			reply(s.conn, dialCode(err), err.Error())
		}
		tx.End(err)
		s.closeUp()
		return false
	}
	if err != nil {
		if !connErr {
			err = fmt.Errorf("server closed the connection without a response: %w", err)
		}
		return fail(err, false)
	}
	var resp *http.Response
	for {
		resp, err = http.ReadResponse(s.upBR, req)
		if err != nil {
			return fail(err, false)
		}
		if resp.StatusCode >= 200 || resp.StatusCode == http.StatusSwitchingProtocols {
			break
		}
		if _, err = s.conn.Write(respRaw); err != nil { // 100, 103
			return fail(err, true)
		}
		if respRaw, err = peekHeader(s.upBR); err != nil {
			return fail(err, true)
		}
	}
	respRaw = editHeader(respRaw, hit.Resp)
	tx.Edit(func(r *capture.Record) {
		r.Status, r.RespHeader, r.FirstByte = resp.StatusCode, string(respRaw), tx.Since()
	})
	if resp.StatusCode == http.StatusSwitchingProtocols {
		s.upgrade(req, respRaw, tx)
		return false
	}

	// The header of an answer without a body may still describe one.
	noBody := resp.Body == http.NoBody && (req.Method == http.MethodHead || noContent(resp.StatusCode))
	closes := !noBody && !chunked(resp.TransferEncoding) && resp.ContentLength < 0
	if len(hit.RespBody) > 0 || hit.HoldResp != nil {
		m := &message{response: true, asked: headerText(req.Header), method: req.Method, url: full, status: resp.StatusCode,
			header:   string(respRaw[bytes.IndexByte(respRaw, '\n')+1:]),
			bodyless: noBody}
		gone := func() <-chan struct{} {
			if s.watch != nil {
				return s.watch.gone
			}
			select {
			case err := <-sent:
				sent <- err // for the check at the end
				return s.watchClient().gone
			default:
				return nil // the request is still on its way
			}
		}
		body, changed, err := s.e.revise(tx, m, resp.ContentLength, resp.Body, hit.RespBody, hit.HoldResp, gone)
		if err != nil {
			return fail(err, true)
		}
		resp.Body = swap(resp.Body, body)
		if changed {
			resp.ContentLength, resp.TransferEncoding, resp.Trailer = int64(len(m.body)), nil, nil
			respRaw = m.rebuild(fmt.Sprintf("%s %d %s", resp.Proto, m.status, http.StatusText(m.status)), respRaw)
			tx.Edit(func(r *capture.Record) { r.Status, r.RespHeader = m.status, string(respRaw) })
		}
	}

	isChunked := !noBody && chunked(resp.TransferEncoding)
	untilClose := !noBody && !isChunked && resp.ContentLength < 0
	drop = drop[:0]
	decode := isChunked && !req.ProtoAtLeast(1, 1)
	if isChunked {
		drop = append(drop, "Content-Length")
	}
	if decode {
		drop = append(drop, "Transfer-Encoding", "Trailer")
	}
	bw := bufio.NewWriterSize(s.conn, 36<<10)
	_, _ = bw.Write(rewriteHeader(s.fromServer(respRaw), "", drop...))
	var out io.Writer = bw
	var cw io.WriteCloser
	if isChunked && !decode {
		cw = httputil.NewChunkedWriter(bw)
		out = cw
	}
	if err := bw.Flush(); err != nil {
		return fail(err, true)
	}
	if err := stream(out, bw.Flush, s.e.slowed(hit.Slow, resp.Body), tx.RespBody()); err != nil {
		return fail(err, true)
	}
	if cw != nil {
		_ = cw.Close()
		_ = resp.Trailer.Write(bw)
		_, _ = bw.WriteString("\r\n")
		if len(resp.Trailer) > 0 {
			tx.Edit(func(r *capture.Record) { r.RespTrail = headerText(resp.Trailer) })
		}
	}
	if err := bw.Flush(); err != nil {
		return fail(err, true)
	}
	// If the server answered before taking the whole request body, the
	// connections are no longer in step.
	select {
	case err = <-sent:
	case <-time.After(time.Second):
		err = errors.New("server answered before the request body was complete")
	}
	if err != nil {
		tx.End(err)
		s.closeUp()
		return false
	}
	tx.End(nil)
	if resp.Close || closes {
		s.closeUp()
	}
	return !resp.Close && !req.Close && !untilClose && !decode
}

// reviseRequest reads the whole body of a request to change it.
func (s *session) reviseRequest(req *http.Request, m *message, hit rules.Hit, tx *capture.Tx) (changed bool, err error) {
	if req.Header.Get("Expect") != "" && req.ContentLength != 0 {
		if _, err := io.WriteString(s.conn, "HTTP/1.1 100 Continue\r\n\r\n"); err != nil {
			return false, err
		}
	}
	empty := req.Body == nil || req.Body == http.NoBody
	old := req.Body
	if empty {
		old = http.NoBody
	}
	gone := func() <-chan struct{} { // asked once the body has been read
		if req.Header.Get("Upgrade") != "" {
			return nil // what follows is not ours to look at
		}
		return s.watchClient().gone
	}
	body, changed, err := s.e.revise(tx, m, req.ContentLength, old, hit.ReqBody, hit.HoldReq, gone)
	if err != nil {
		return false, err
	}
	if !empty {
		req.Body = swap(old, body)
	}
	if changed {
		req.Body, req.ContentLength, req.TransferEncoding, req.Trailer = io.NopCloser(body), int64(len(m.body)), nil, nil
		if len(m.body) == 0 {
			req.Body = http.NoBody
		}
	}
	return changed, nil
}

func noContent(status int) bool {
	return status == http.StatusNoContent || status == http.StatusNotModified
}

func (s *session) sendBody(up net.Conn, req *http.Request, tx *capture.Tx, done chan<- error) {
	bw := bufio.NewWriterSize(up, 36<<10)
	var out io.Writer = bw
	var cw io.WriteCloser
	if chunked(req.TransferEncoding) {
		cw = httputil.NewChunkedWriter(bw)
		out = cw
	}
	err := stream(out, bw.Flush, req.Body, tx.ReqBody())
	if err == nil && cw != nil {
		_ = cw.Close()
		_ = req.Trailer.Write(bw)
		_, _ = bw.WriteString("\r\n")
	}
	if err == nil {
		err = bw.Flush()
	}
	if err != nil && !errors.Is(err, net.ErrClosed) {
		err = fmt.Errorf("sending request body: %w", err)
	}
	done <- err
}

// stream copies src to dst and flushes after every read, so events reach the
// client as soon as they arrive.
func stream(dst io.Writer, flush func() error, src io.Reader, tap io.Writer) error {
	buf := make([]byte, 32<<10)
	for {
		n, rerr := src.Read(buf)
		if n > 0 {
			if _, err := dst.Write(buf[:n]); err != nil {
				return err
			}
			if err := flush(); err != nil {
				return err
			}
			_, _ = tap.Write(buf[:n])
		}
		if rerr == io.EOF {
			return nil
		}
		if rerr != nil {
			return rerr
		}
	}
}

func headerText(h http.Header) string {
	var b strings.Builder
	_ = h.Write(&b)
	return b.String()
}

func (s *session) upgrade(req *http.Request, respRaw []byte, tx *capture.Tx) {
	defer s.closeUp()
	if _, err := s.conn.Write(respRaw); err != nil {
		tx.End(err)
		return
	}
	var tapUp, tapDown io.Writer = tx.ReqBody(), tx.RespBody()
	if strings.EqualFold(req.Header.Get("Upgrade"), "websocket") {
		tx.Edit(func(r *capture.Record) { r.Kind = "websocket" })
		tapUp = &wsTap{tx: tx, client: true, body: tapUp}
		tapDown = &wsTap{tx: tx, body: tapDown}
	}
	var a, b int64
	pipe(s.conn, s.br, s.up, s.upBR, &a, &b, tapUp, tapDown)
	tx.End(nil)
}
