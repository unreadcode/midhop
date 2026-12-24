// Package dial is the engine's only way out to the network.
package dial

import (
	"bufio"
	"context"
	"encoding/base64"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

// Dialer reaches a target directly or through one upstream proxy. Host names
// are handed to the upstream unresolved. Direct dials use the operating
// system's resolver, so a TUN's fake-ip answers keep working, and no address
// range (198.18.0.0/15 included) is treated as special.
type Dialer struct {
	Upstream *url.URL // nil means direct; once in use, change it with Use
	Bypass   []string // host rules that skip the upstream (NO_PROXY syntax)

	mu   sync.RWMutex
	down atomic.Bool
}

// Current returns the upstream in use, or nil.
func (d *Dialer) Current() *url.URL {
	d.mu.RLock()
	defer d.mu.RUnlock()
	return d.Upstream
}

// Use switches new connections to another upstream.
func (d *Dialer) Use(u *url.URL) {
	d.mu.Lock()
	defer d.mu.Unlock()
	d.Upstream = u
	d.down.Store(false)
}

// Down reports whether the last attempt to reach the upstream itself failed.
func (d *Dialer) Down() bool { return d.down.Load() }

// Parse reads an upstream address. An empty string or "direct" means none.
func Parse(s string) (*url.URL, error) {
	if s == "" || s == "direct" {
		return nil, nil
	}
	if !strings.Contains(s, "://") {
		s = "http://" + s
	}
	u, err := url.Parse(s)
	if err != nil {
		return nil, err
	}
	switch u.Scheme {
	case "http", "socks5", "socks5h":
	default:
		return nil, fmt.Errorf("unsupported upstream scheme %q (use http or socks5)", u.Scheme)
	}
	if u.Hostname() == "" {
		return nil, fmt.Errorf("upstream %q has no host", s)
	}
	if u.Port() == "" {
		port := "80"
		if u.Scheme != "http" {
			port = "1080"
		}
		u.Host = net.JoinHostPort(u.Hostname(), port)
	}
	return u, nil
}

// Route returns the upstream that a new connection to addr would go through,
// or nil if it would go there directly.
func (d *Dialer) Route(addr string) *url.URL {
	host, _, err := net.SplitHostPort(addr)
	if up := d.Current(); err == nil && up != nil && !IsLoopback(host) && !d.bypassed(host) {
		return up
	}
	return nil
}

// Dial connects to addr ("host:port"). The connection is a *Conn, and the
// error an *Error, so both tell how long it took.
func (d *Dialer) Dial(ctx context.Context, addr string) (net.Conn, error) {
	t := Times{Start: time.Now()}
	c, err := d.dial(ctx, addr, &t)
	if err != nil {
		return nil, &Error{err, t}
	}
	return &Conn{Conn: c, times: t}, nil
}

func (d *Dialer) dial(ctx context.Context, addr string, t *Times) (net.Conn, error) {
	ctx, cancel := context.WithTimeout(ctx, 30*time.Second)
	defer cancel()
	if _, _, err := net.SplitHostPort(addr); err != nil {
		return nil, err
	}
	nd := &net.Dialer{Timeout: 30 * time.Second, KeepAlive: 30 * time.Second}
	up := d.Route(addr)
	if up == nil {
		return t.connect(ctx, nd, addr, true)
	}
	c, err := t.connect(ctx, nd, up.Host, false)
	if d.Current() == up && !errors.Is(err, context.Canceled) {
		d.down.Store(err != nil)
	}
	if err != nil {
		return nil, fmt.Errorf("upstream proxy %s is unreachable: %w", up.Host, err)
	}
	greeted := time.Now()
	defer func() { t.Tunnel = max(time.Since(greeted), shortest) }()
	stop := context.AfterFunc(ctx, func() { _ = c.SetDeadline(time.Unix(1, 0)) })
	var out net.Conn
	if up.Scheme == "http" {
		out, err = connectHTTP(up, c, addr)
	} else {
		out, err = c, connectSOCKS(up, c, addr)
	}
	if !stop() && err == nil {
		err = ctx.Err()
	}
	if err != nil {
		c.Close()
		return nil, fmt.Errorf("upstream proxy %s: %w", up.Host, err)
	}
	return out, nil
}

func connectHTTP(up *url.URL, c net.Conn, addr string) (net.Conn, error) {
	req := "CONNECT " + addr + " HTTP/1.1\r\nHost: " + addr + "\r\n"
	if u := up.User; u != nil {
		p, _ := u.Password()
		req += "Proxy-Authorization: Basic " + base64.StdEncoding.EncodeToString([]byte(u.Username()+":"+p)) + "\r\n"
	}
	if _, err := io.WriteString(c, req+"\r\n"); err != nil {
		return nil, err
	}
	br := bufio.NewReader(c)
	resp, err := http.ReadResponse(br, &http.Request{Method: http.MethodConnect})
	if err != nil {
		return nil, err
	}
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("refused CONNECT %s: %s", addr, resp.Status)
	}
	if br.Buffered() == 0 {
		return c, nil
	}
	return &prefixed{Conn: c, r: br}, nil
}

type prefixed struct {
	net.Conn
	r *bufio.Reader
}

func (p *prefixed) Read(b []byte) (int, error) { return p.r.Read(b) }

func (p *prefixed) CloseWrite() error {
	if cw, ok := p.Conn.(interface{ CloseWrite() error }); ok {
		return cw.CloseWrite()
	}
	return p.Conn.Close()
}

func connectSOCKS(up *url.URL, c net.Conn, addr string) error {
	host, portStr, err := net.SplitHostPort(addr)
	if err != nil {
		return err
	}
	port, err := strconv.ParseUint(portStr, 10, 16)
	if err != nil {
		return err
	}
	method := byte(0)
	if up.User != nil {
		method = 2
	}
	if _, err := c.Write([]byte{5, 1, method}); err != nil {
		return err
	}
	var b [262]byte
	if _, err := io.ReadFull(c, b[:2]); err != nil {
		return err
	}
	if b[0] != 5 || b[1] != method {
		return errors.New("SOCKS5 authentication method refused")
	}
	if method == 2 {
		p, _ := up.User.Password()
		u := up.User.Username()
		if len(u) > 255 || len(p) > 255 {
			return errors.New("SOCKS5 credentials too long")
		}
		m := append([]byte{1, byte(len(u))}, u...)
		m = append(append(m, byte(len(p))), p...)
		if _, err := c.Write(m); err != nil {
			return err
		}
		if _, err := io.ReadFull(c, b[:2]); err != nil {
			return err
		}
		if b[1] != 0 {
			return errors.New("SOCKS5 credentials refused")
		}
	}
	m := []byte{5, 1, 0}
	if ip, err := netip.ParseAddr(host); err == nil {
		if ip = ip.Unmap(); ip.Is4() {
			m = append(m, 1)
		} else {
			m = append(m, 4)
		}
		m = append(m, ip.AsSlice()...)
	} else {
		if len(host) > 255 {
			return errors.New("host name too long")
		}
		m = append(append(m, 3, byte(len(host))), host...)
	}
	if _, err := c.Write(binary.BigEndian.AppendUint16(m, uint16(port))); err != nil {
		return err
	}
	if _, err := io.ReadFull(c, b[:4]); err != nil {
		return err
	}
	if b[1] != 0 {
		return fmt.Errorf("SOCKS5 connect to %s failed (code %d)", addr, b[1])
	}
	n := 0
	switch b[3] {
	case 1:
		n = 4
	case 4:
		n = 16
	case 3:
		if _, err := io.ReadFull(c, b[:1]); err != nil {
			return err
		}
		n = int(b[0])
	default:
		return errors.New("malformed SOCKS5 reply")
	}
	_, err = io.ReadFull(c, b[:n+2])
	return err
}

// IsLoopback reports whether host is this machine.
func IsLoopback(host string) bool {
	h := strings.ToLower(strings.TrimSuffix(host, "."))
	if h == "localhost" || strings.HasSuffix(h, ".localhost") {
		return true
	}
	ip, err := netip.ParseAddr(h)
	return err == nil && ip.Unmap().IsLoopback()
}

func (d *Dialer) bypassed(host string) bool { return Match(d.Bypass, host) }

// Match reports whether host matches a rule: "*", a CIDR, an address, or a
// domain that also covers its subdomains.
func Match(rules []string, host string) bool {
	h := strings.ToLower(strings.TrimSuffix(host, "."))
	ip, ipErr := netip.ParseAddr(h)
	for _, r := range rules {
		r = strings.ToLower(strings.TrimSpace(r))
		if r == "" {
			continue
		}
		if r == "*" || r == h {
			return true
		}
		if p, err := netip.ParsePrefix(r); err == nil {
			if ipErr == nil && p.Contains(ip.Unmap()) {
				return true
			}
			continue
		}
		if r = strings.TrimPrefix(strings.TrimPrefix(r, "*"), "."); r != "" && ipErr != nil && (h == r || strings.HasSuffix(h, "."+r)) {
			return true
		}
	}
	return false
}
