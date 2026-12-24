// Package engine is the intercepting proxy.
package engine

import (
	"bufio"
	"bytes"
	"context"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"midhop/internal/ca"
	"midhop/internal/capture"
	"midhop/internal/dial"
	"midhop/internal/proc"
	"midhop/internal/rules"
)

// PingPath answers with the instance ID, so other processes can tell whether
// the engine that owns a port is still alive.
const PingPath = "/__midhop/ping"

const maxHeader = 64 << 10

// RefusedByClient begins the error of a connection whose client did not
// accept the certificate.
const RefusedByClient = "client rejected the TLS handshake"

// Engine accepts proxy connections on this machine and, if asked to, from
// other devices.
type Engine struct {
	ID          string
	CA          *ca.CA
	Dialer      *dial.Dialer
	Store       *capture.Store
	Passthrough []string       // hosts tunnelled without decryption; once in use, change it with SetPassthrough
	Rules       *rules.Set     // may be nil
	Roots       *x509.CertPool // nil means the system roots
	Log         *log.Logger

	ln    net.Listener
	share net.Listener // for other devices, see Share; guarded by mu
	h2srv *http.Server
	h2ln  *chanListener
	wg    sync.WaitGroup
	mu    sync.Mutex
	conns map[net.Conn]net.Listener // and where each came in
	down  bool
	// Other devices by IP address; guarded by mu.
	devices map[string]*Device
	quit    chan struct{} // closed by Close

	remote   *http.Transport
	replayed sync.Map // client addresses of requests sent from here
	sockets  sync.Map // *socket by the ID of its record

	links atomic.Int64 // connections of clients so far
	loop  loopGuard
	holds holds
	procs proc.Finder

	pass  atomic.Pointer[[]string] // replaces Passthrough
	certs atomic.Pointer[[]loadedCert]

	sharing       sync.Mutex // one call of Share or SetReverse at a time
	reverse       []Reverse  // guarded by sharing, as is the next
	reverseFailed map[Reverse]error
	reversed      map[string]*reversePort // by address; guarded by mu
	fromReverse   sync.Map                // own addresses of connections made for them

	probeMu sync.Mutex
	probe   string
	probed  chan struct{}
}

// NewID returns a random identifier.
func NewID() string {
	b := make([]byte, 8)
	_, _ = rand.Read(b)
	return hex.EncodeToString(b)
}

// Listen starts serving on addr.
func (e *Engine) Listen(addr string) error {
	if e.ID == "" {
		e.ID = NewID()
	}
	if e.Log == nil {
		e.Log = log.New(io.Discard, "", 0)
	}
	ln, err := net.Listen("tcp", addr)
	if err != nil {
		return err
	}
	if isSelf(e.Dialer.Current(), ln.Addr().String()) {
		ln.Close()
		return errSelf
	}
	e.ln, e.conns = ln, map[net.Conn]net.Listener{}
	e.quit = make(chan struct{})
	e.startH2()
	e.startRemote()
	e.wg.Add(1)
	go e.accept(ln)
	return nil
}

func (e *Engine) accept(ln net.Listener) {
	defer e.wg.Done()
	for {
		c, err := ln.Accept()
		if err != nil {
			if errors.Is(err, net.ErrClosed) {
				return
			}
			time.Sleep(20 * time.Millisecond) // for example out of descriptors
			continue
		}
		base, ok := e.trackFrom(c, ln)
		if !ok {
			c.Close()
			continue
		}
		e.wg.Add(1)
		go func() {
			defer e.wg.Done()
			defer e.untrack(c)
			e.serve(c, base)
		}()
	}
}

// Share also listens on another address of this machine, on the same port, so
// that other devices can use the proxy. It replaces the address shared before
// and drops its connections. An empty ip only ends that.
func (e *Engine) Share(ip string) error {
	e.sharing.Lock()
	defer e.sharing.Unlock()
	var ln net.Listener
	if ip != "" {
		a, err := netip.ParseAddr(ip)
		if err != nil || a.IsLoopback() || a.IsUnspecified() || a.IsMulticast() {
			return fmt.Errorf("%q is not an address that other devices can use", ip)
		}
		addr := net.JoinHostPort(ip, port(e.Addr()))
		if e.Shared() == addr {
			return nil
		}
		if up := e.Dialer.Current(); up != nil && up.Host == addr {
			return errSelf
		}
		if ln, err = net.Listen("tcp", addr); err != nil {
			return err
		}
	}
	e.mu.Lock()
	if e.down {
		e.mu.Unlock()
		if ln != nil {
			ln.Close()
		}
		return net.ErrClosed
	}
	old := e.share
	e.share, e.devices = ln, nil
	var cs []net.Conn
	for c, from := range e.conns {
		if old != nil && from == old {
			cs = append(cs, c)
		}
	}
	if ln != nil {
		e.wg.Add(1)
		go e.accept(ln)
	}
	e.mu.Unlock()
	if old != nil {
		old.Close()
	}
	for _, c := range cs {
		c.Close()
	}
	for _, err := range e.applyReverse() {
		e.Log.Print(err)
	}
	return nil
}

// Shared returns the address for other devices, or "".
func (e *Engine) Shared() string {
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.share == nil {
		return ""
	}
	return e.share.Addr().String()
}

var errSelf = errors.New("the upstream proxy is this engine itself")

func isSelf(up *url.URL, addr string) bool {
	return up != nil && dial.IsLoopback(up.Hostname()) && up.Port() == port(addr)
}

// SetUpstream switches to another upstream, unless that would form a loop.
func (e *Engine) SetUpstream(ctx context.Context, up *url.URL) error {
	if isSelf(up, e.Addr()) || up != nil && up.Host == e.Shared() {
		return errSelf
	}
	old := e.Dialer.Current()
	e.Dialer.Use(up)
	if err := e.CheckLoop(ctx); err != nil {
		e.Dialer.Use(old)
		return err
	}
	return nil
}

// SetPassthrough applies to new connections.
func (e *Engine) SetPassthrough(hosts []string) {
	hosts = slices.Clone(hosts)
	e.pass.Store(&hosts)
}

func (e *Engine) passthrough() []string {
	if p := e.pass.Load(); p != nil {
		return *p
	}
	return e.Passthrough
}

func port(addr string) string { _, p, _ := net.SplitHostPort(addr); return p }

// Addr returns the listening address.
func (e *Engine) Addr() string { return e.ln.Addr().String() }

// ClientAddr returns the address programs on this machine should use. It
// differs from Addr when listening on every interface.
func (e *Engine) ClientAddr() string { return clientAddr(e.Addr()) }

func clientAddr(addr string) string {
	h, p, err := net.SplitHostPort(addr)
	if ip := net.ParseIP(h); err == nil && ip != nil && ip.IsUnspecified() {
		return net.JoinHostPort("127.0.0.1", p)
	}
	return addr
}

// track registers a connection that Close must end.
func (e *Engine) track(c net.Conn) bool {
	e.mu.Lock()
	defer e.mu.Unlock()
	if !e.down {
		e.conns[c] = nil
	}
	return !e.down
}

// trackFrom does the same for one that a listener accepted, unless that has
// been closed since. It also returns the server that the listener stands for,
// if it is not the proxy.
func (e *Engine) trackFrom(c net.Conn, ln net.Listener) (base *url.URL, ok bool) {
	e.mu.Lock()
	defer e.mu.Unlock()
	base = e.behind(ln)
	if e.down || ln != e.ln && ln != e.share && base == nil {
		return nil, false
	}
	e.conns[c] = ln
	return base, true
}

// enter registers a running handler that Close must wait for.
func (e *Engine) enter() bool {
	e.mu.Lock()
	defer e.mu.Unlock()
	if !e.down {
		e.wg.Add(1)
	}
	return !e.down
}

// begin records a request. Those the user sends from here are recorded even
// while the recording is paused.
func (e *Engine) begin(kind, client, method, url string) *capture.Tx {
	if _, ok := e.replayed.Load(client); ok {
		return e.Store.Record(kind, client, method, url)
	}
	return e.Store.Begin(kind, client, method, url)
}

func (e *Engine) untrack(c net.Conn) {
	c.Close()
	e.mu.Lock()
	delete(e.conns, c)
	e.mu.Unlock()
}

// Close stops the engine and drops open connections.
func (e *Engine) Close() {
	e.mu.Lock()
	if !e.down {
		close(e.quit)
	}
	e.down = true
	cs := make([]net.Conn, 0, len(e.conns))
	for c := range e.conns {
		cs = append(cs, c)
	}
	lns := []net.Listener{e.ln}
	if e.share != nil {
		lns = append(lns, e.share)
	}
	for _, p := range e.reversed {
		lns = append(lns, p.ln)
	}
	e.mu.Unlock()
	for _, ln := range lns {
		ln.Close()
	}
	for _, c := range cs {
		c.Close()
	}
	e.h2srv.Close()
	e.wg.Wait()
	e.remote.CloseIdleConnections()
}

// ErrUpstreamLoop means that the upstream must not be used at all, as opposed
// to one that is down.
var ErrUpstreamLoop = errors.New("proxy loop: the upstream proxy sends traffic back to this engine")

// CheckLoop asks the upstream for a random name. If that request arrives at
// this engine, the upstream sends traffic back here.
func (e *Engine) CheckLoop(ctx context.Context) error {
	if e.Dialer.Current() == nil {
		return nil
	}
	name, hit := "midhop-loop-"+NewID()+".invalid", make(chan struct{})
	e.probeMu.Lock()
	e.probe, e.probed = name, hit
	e.probeMu.Unlock()
	defer func() { e.probeMu.Lock(); e.probe = ""; e.probeMu.Unlock() }()
	ctx, cancel := context.WithTimeout(ctx, 3*time.Second)
	defer cancel()
	failed := make(chan error, 1)
	go func() {
		c, err := e.Dialer.Dial(ctx, name+":80")
		if err == nil {
			// Some proxies accept CONNECT before they connect, so push a byte
			// through and wait for the far end to react.
			_, _ = io.WriteString(c, "GET / HTTP/1.1\r\nHost: "+name+"\r\n\r\n")
			_ = c.SetReadDeadline(time.Now().Add(1500 * time.Millisecond))
			_, _ = c.Read(make([]byte, 1))
			c.Close()
		}
		failed <- err
	}()
	select {
	case <-hit:
		return ErrUpstreamLoop
	case err := <-failed:
		select {
		case <-hit:
			return ErrUpstreamLoop
		default:
		}
		var op *net.OpError
		if errors.As(err, &op) && op.Op == "dial" {
			return err // the upstream itself is down
		}
		return nil
	case <-ctx.Done():
		return nil
	}
}

func (e *Engine) isProbe(host string) bool {
	e.probeMu.Lock()
	defer e.probeMu.Unlock()
	if e.probe == "" || !strings.EqualFold(host, e.probe) {
		return false
	}
	select {
	case <-e.probed:
	default:
		close(e.probed)
	}
	return true
}

func (e *Engine) serve(c net.Conn, base *url.URL) {
	s := &session{e: e, conn: c, base: base, br: bufio.NewReaderSize(c, maxHeader), client: c.RemoteAddr().String(), link: e.newLink(c)}
	if from, ok := c.RemoteAddr().(*net.TCPAddr); ok {
		s.origin = e.procs.Find(from.AddrPort(), c.LocalAddr().(*net.TCPAddr).AddrPort())
	}
	defer s.closeUp()
	s.serveH1()
}

func reply(w io.Writer, code int, msg string) {
	fmt.Fprintf(w, "HTTP/1.1 %d %s\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: %d\r\nConnection: close\r\nX-Proxy-Error: midhop\r\n\r\n%s\n",
		code, http.StatusText(code), len(msg)+1, msg)
}

func dialCode(err error) int {
	if errors.Is(err, ErrLoop) {
		return http.StatusLoopDetected
	}
	return http.StatusBadGateway
}

// serverFirst lists ports whose protocols wait for the server to talk, so
// looking at the client's first bytes would hang.
var serverFirst = map[string]bool{"21": true, "22": true, "23": true, "25": true, "110": true, "143": true, "587": true, "3306": true, "5900": true}

// connect handles a CONNECT request. The upstream is reached before the
// client hears "200", so a failure shows up as a proxy error and not as a TLS
// error.
func (s *session) connect(req *http.Request) {
	s.note(func(d *Device) { d.Proxied = true })
	addr := req.Host
	if _, _, err := net.SplitHostPort(addr); err != nil {
		addr = net.JoinHostPort(strings.Trim(addr, "[]"), "443")
	}
	host, prt, _ := net.SplitHostPort(addr)
	if s.e.isProbe(host) {
		reply(s.conn, http.StatusLoopDetected, "loop probe")
		return
	}
	spoke, err := s.e.loop.begin([]byte("silent "+addr), maxSilent)
	if err != nil {
		s.e.loop.refuse(addr)
	} else if s.e.loop.refused(addr) {
		spoke()
		err = ErrLoop
	}
	var up net.Conn
	if err == nil {
		defer spoke()
		up, err = s.e.Dialer.Dial(context.Background(), addr)
	}
	// A rule may answer for a server that does not exist, so go on without it.
	passed := dial.Match(s.e.passthrough(), host) || serverFirst[prt]
	upErr := err
	if err != nil && (passed || errors.Is(err, ErrLoop) || !s.e.Rules.MayAnswer(host)) {
		s.refuse(addr, err)
		return
	}
	if up != nil {
		if !s.e.track(up) {
			up.Close()
			return
		}
		defer s.e.untrack(up)
	}
	if _, err := io.WriteString(s.conn, "HTTP/1.1 200 Connection Established\r\n\r\n"); err != nil {
		return
	}
	if serverFirst[prt] {
		s.tunnel(up, addr)
		return
	}
	first, err := s.br.Peek(1)
	spoke()
	if err != nil {
		return
	}
	if first[0] == 0x16 && s.e.loop.returned(s.br) {
		s.e.loop.refuse(addr)
		tx := s.begin("event", "TLS", "https://"+addr+"/")
		tx.End(ErrLoop)
		return
	}
	if passed {
		s.e.loop.noteTunnel(s.br)
		s.tunnel(up, addr)
		return
	}
	switch {
	case first[0] == 0x16:
		s.intercept(up, upErr, host, addr)
	case first[0] >= 'A' && first[0] <= 'Z' && looksHTTP(s.br):
		n := &session{e: s.e, conn: s.conn, br: s.br, client: s.client, origin: s.origin, link: s.link, scheme: "http", addr: addr}
		if up != nil {
			n.setUp(up, target{"http", addr, ""})
		}
		defer n.closeUp()
		n.serveH1()
	case up == nil:
		tx := s.begin("tunnel", "CONNECT", addr)
		noteFailure(tx, upErr)
		tx.End(upErr)
	default:
		s.tunnel(up, addr)
	}
}

// refuse tells the client that the server cannot be reached.
func (s *session) refuse(addr string, err error) {
	tx := s.begin("tunnel", "CONNECT", addr)
	noteFailure(tx, err)
	tx.Edit(func(r *capture.Record) { r.Status = dialCode(err) })
	tx.End(err)
	reply(s.conn, dialCode(err), err.Error())
}

func looksHTTP(br *bufio.Reader) bool {
	for n := 1; n <= 16; n++ {
		b, err := br.Peek(n)
		if err != nil {
			return false
		}
		switch ch := b[n-1]; {
		case ch == ' ':
			// "PRI * HTTP/2.0" opens cleartext HTTP/2, which is tunnelled.
			return n > 3 && !bytes.Equal(b, []byte("PRI "))
		case ch < 'A' || ch > 'Z':
			return false
		}
	}
	return false
}

// intercept terminates TLS on both sides. The upstream handshake runs first,
// inside the client's, so the client is offered exactly the protocol the
// server chose. up is nil if the server could not be reached, with the reason
// in upErr.
func (s *session) intercept(up net.Conn, upErr error, host, addr string) {
	var (
		upTLS *tls.Conn
		alpn  []string
		name  = host
	)
	cfg := &tls.Config{GetConfigForClient: func(h *tls.ClientHelloInfo) (*tls.Config, error) {
		s.link = greeted(s.link, h)
		if h.ServerName != "" {
			name = h.ServerName
		}
		for _, p := range h.SupportedProtos {
			if p == "h2" || p == "http/1.1" {
				alpn = append(alpn, p)
			}
		}
		if up != nil {
			upTLS, upErr = s.e.handshake(up, name, alpn)
			s.link.TLS.Asked, s.link.TLS.Sent = identified(upTLS)
		}
		leaf, err := s.e.CA.Leaf(name)
		if err != nil {
			return nil, err
		}
		out := &tls.Config{Certificates: []tls.Certificate{*leaf}, SessionTicketsDisabled: true}
		proto := "http/1.1" // also carries the error page if the upstream failed
		if upErr == nil && upTLS.ConnectionState().NegotiatedProtocol != "" {
			proto = upTLS.ConnectionState().NegotiatedProtocol
		}
		for _, p := range alpn {
			if p == proto {
				out.NextProtos = []string{proto}
			}
		}
		return out, nil
	}}
	down := tls.Server(&prefixConn{Conn: s.conn, br: s.br}, cfg)
	ctx, cancel := context.WithTimeout(context.Background(), 45*time.Second)
	err := down.HandshakeContext(ctx)
	cancel()
	if errors.Is(err, net.ErrClosed) {
		return // the engine is stopping
	}
	if err != nil {
		s.note(func(d *Device) { d.Refused = name })
		tx := s.begin("event", "TLS", "https://"+addr+"/")
		// A client that pins certificates or lacks the CA ends up here.
		tx.End(fmt.Errorf(RefusedByClient+" for %s (certificate pinning or CA not trusted; consider --passthrough %s): %w", name, name, err))
		return
	}
	s.note(func(d *Device) { d.HTTPS = true })
	st := down.ConnectionState()
	s.link.TLS.ClientVersion, s.link.TLS.ClientCipher = tls.VersionName(st.Version), tls.CipherSuiteName(st.CipherSuite)
	if upErr != nil && !errors.Is(upErr, ErrLoop) && s.e.Rules.MayAnswer(name) {
		n := &session{e: s.e, conn: down, br: bufio.NewReaderSize(down, maxHeader), client: s.client, origin: s.origin, link: s.link, scheme: "https", addr: addr, sni: name, alpn: alpn}
		defer n.closeUp()
		defer down.Close()
		n.serveH1()
		return
	}
	if upErr != nil {
		br := bufio.NewReader(down)
		tx := s.begin("http", "TLS", "https://"+addr+"/")
		noteFailure(tx, upErr)
		tx.Edit(func(r *capture.Record) { r.Status = dialCode(upErr) })
		tx.End(upErr)
		if _, err := http.ReadRequest(br); err == nil {
			reply(down, dialCode(upErr), "TLS to the server failed: "+upErr.Error())
		}
		down.Close()
		return
	}
	if down.ConnectionState().NegotiatedProtocol == "h2" {
		s.serveH2(down, upTLS, name, addr, alpn)
		return
	}
	n := &session{e: s.e, conn: down, br: bufio.NewReaderSize(down, maxHeader), client: s.client, origin: s.origin, link: s.link, scheme: "https", addr: addr, sni: name, alpn: alpn}
	n.setUp(upTLS, target{"https", addr, name})
	defer n.closeUp()
	defer down.Close()
	n.serveH1()
}

func (e *Engine) handshake(c net.Conn, name string, alpn []string) (*tls.Conn, error) {
	hc := &helloConn{Conn: c, g: &e.loop}
	t := tls.Client(hc, &tls.Config{ServerName: name, NextProtos: alpn, RootCAs: e.Roots,
		GetClientCertificate: func(*tls.CertificateRequestInfo) (*tls.Certificate, error) { return e.identify(hc, name) }})
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	began := time.Now()
	err := t.HandshakeContext(ctx)
	dc, timed := c.(*dial.Conn)
	if timed {
		dc.Secured(time.Since(began))
	}
	if hc.forget != nil {
		hc.forget()
	}
	if err != nil && e.loop.wasHit(hc.hit) {
		err = ErrLoop
	} else if err != nil && hc.asked && hc.sent == "" {
		err = fmt.Errorf("%w (the server asks for a client certificate)", err)
	}
	if err != nil && timed {
		err = &dial.Error{Err: err, Times: dc.Times()}
	}
	return t, err
}

type prefixConn struct {
	net.Conn
	br *bufio.Reader
}

func (p *prefixConn) Read(b []byte) (int, error) { return p.br.Read(b) }

// tunnel relays bytes untouched.
func (s *session) tunnel(up net.Conn, addr string) {
	tx := s.begin("tunnel", "CONNECT", addr)
	noteSetup(tx, up)
	var a, b int64
	pipe(s.conn, s.br, up, up, &a, &b, nil, nil)
	tx.Edit(func(r *capture.Record) { r.Status, r.Req.Size, r.Resp.Size = 200, a, b })
	tx.End(nil)
}

// pipe relays both directions, passes half-closes on, and returns once both
// directions ended.
func pipe(down net.Conn, downR io.Reader, up net.Conn, upR io.Reader, sent, recv *int64, tapUp, tapDown io.Writer) {
	cp := func(dst net.Conn, src io.Reader, n *int64, tap io.Writer) {
		var err error
		if tap == nil {
			*n, err = io.Copy(dst, src)
		} else {
			*n, err = io.Copy(io.MultiWriter(dst, tap), src)
		}
		if cw, ok := dst.(interface{ CloseWrite() error }); ok && err == nil {
			_ = cw.CloseWrite()
			return
		}
		down.Close()
		up.Close()
	}
	var wg sync.WaitGroup
	wg.Add(2)
	go func() { defer wg.Done(); cp(up, downR, sent, tapUp) }()
	go func() { defer wg.Done(); cp(down, upR, recv, tapDown) }()
	wg.Wait()
}
