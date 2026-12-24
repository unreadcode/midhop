package engine

import (
	"bytes"
	"errors"
	"fmt"
	"maps"
	"net"
	"net/http"
	"net/url"
	"slices"
	"strconv"
	"strings"
	"time"

	"midhop/internal/dial"
	"midhop/internal/rules"
)

// Reverse is a port of this machine that stands for a server: what is sent to
// it goes there. It is for programs that know nothing of proxies, and needs no
// certificate, because it speaks plain HTTP.
type Reverse struct {
	Port int    `json:"port"`
	To   string `json:"to"` // "https://api.example.com", perhaps with a path

	// Problem tells why the port cannot be used. It is not a setting.
	Problem string `json:"problem,omitempty"`
}

// Clean returns the usual form, or what is wrong with it.
func (r Reverse) Clean() (Reverse, error) {
	to := strings.TrimSpace(r.To)
	if to == "" {
		return r, errors.New("reverse proxy: the server is missing")
	}
	if !strings.Contains(to, "://") {
		scheme := "https://"
		if u, err := url.Parse("http://" + to); err == nil && dial.IsLoopback(u.Hostname()) {
			scheme = "http://"
		}
		to = scheme + to
	}
	u, err := url.Parse(to)
	if err != nil || u.Scheme != "http" && u.Scheme != "https" || u.Hostname() == "" || u.User != nil || u.RawQuery != "" || u.Fragment != "" {
		return r, fmt.Errorf("reverse proxy: %q is not an address like https://api.example.com", r.To)
	}
	if r.Port < 1 || r.Port > 65535 {
		return r, fmt.Errorf("reverse proxy: %d is not a port", r.Port)
	}
	return Reverse{Port: r.Port, To: strings.TrimRight(u.String(), "/")}, nil
}

// reversePort is a listener for one of them.
type reversePort struct {
	ln net.Listener
	to string
	u  *url.URL
}

// SetReverse replaces the ports. Those that stay the same keep their
// connections. The result has the ones that cannot be used, and why.
func (e *Engine) SetReverse(list []Reverse) map[Reverse]error {
	e.sharing.Lock()
	defer e.sharing.Unlock()
	e.reverse = slices.Clone(list)
	return maps.Clone(e.applyReverse())
}

// applyReverse opens and closes ports as e.reverse says, and tries again those
// that did not work. e.sharing is held.
func (e *Engine) applyReverse() map[Reverse]error {
	failed := map[Reverse]error{}
	ports := map[int]bool{}
	var good []Reverse
	for _, r := range e.reverse {
		c, err := r.Clean()
		if err == nil && ports[c.Port] {
			err = fmt.Errorf("reverse proxy: port %d is there twice", c.Port)
		}
		if err == nil && strconv.Itoa(c.Port) == port(e.Addr()) {
			err = fmt.Errorf("reverse proxy: port %d is the one of Midhop itself", c.Port)
		}
		if err != nil {
			failed[r] = err
			continue
		}
		ports[c.Port] = true
		good = append(good, c)
	}
	own, _ := strconv.Atoi(port(e.Addr()))
	ports[own] = true
	kept := good[:0]
	for _, r := range good {
		u, _ := url.Parse(r.To)
		if n, _ := strconv.Atoi(port(withPort(u))); dial.IsLoopback(u.Hostname()) && ports[n] {
			failed[r] = fmt.Errorf("reverse proxy: %s leads back to Midhop", r.To)
			continue
		}
		kept = append(kept, r)
	}
	for r, err := range e.bindReverse(kept) {
		failed[r] = err
	}
	e.reverseFailed = failed
	return failed
}

// Explain notes in the list what does not work at the moment.
func (e *Engine) Explain(list []Reverse) {
	e.sharing.Lock()
	defer e.sharing.Unlock()
	for i, r := range list {
		if err := e.reverseFailed[r]; err != nil {
			list[i].Problem = err.Error()
		}
	}
}

// bindReverse opens the ports that are missing and closes those that are not
// wanted any more: each at this machine and, while the proxy is shared, at that
// address. e.sharing is held.
func (e *Engine) bindReverse(list []Reverse) map[Reverse]error {
	hosts := []string{"127.0.0.1"}
	if shared := e.Shared(); shared != "" {
		h, _, _ := net.SplitHostPort(shared)
		hosts = append(hosts, h)
	}
	want := map[string]Reverse{}
	for _, r := range list {
		for _, h := range hosts {
			want[net.JoinHostPort(h, strconv.Itoa(r.Port))] = r
		}
	}
	var old []net.Listener
	e.mu.Lock()
	for addr, p := range e.reversed {
		if want[addr].To == p.to {
			delete(want, addr)
			continue
		}
		delete(e.reversed, addr)
		old = append(old, p.ln)
	}
	var cs []net.Conn
	for c, from := range e.conns {
		for _, ln := range old {
			if from == ln {
				cs = append(cs, c)
			}
		}
	}
	e.mu.Unlock()
	for _, ln := range old {
		ln.Close()
	}
	for _, c := range cs {
		c.Close()
	}
	failed := map[Reverse]error{}
	for addr, r := range want {
		ln, err := listenAlone(addr)
		if err != nil {
			failed[r] = fmt.Errorf("reverse proxy: port %d cannot be used: %w", r.Port, err)
			continue
		}
		u, _ := url.Parse(r.To)
		e.mu.Lock()
		if e.down {
			e.mu.Unlock()
			ln.Close()
			return failed
		}
		if e.reversed == nil {
			e.reversed = map[string]*reversePort{}
		}
		e.reversed[addr] = &reversePort{ln, r.To, u}
		e.wg.Add(1)
		go e.accept(ln)
		e.mu.Unlock()
	}
	return failed
}

// listenAlone does not take a port away from a program that listens on all
// addresses, which macOS would allow.
func listenAlone(addr string) (net.Listener, error) {
	if c, err := net.DialTimeout("tcp", addr, 300*time.Millisecond); err == nil {
		c.Close()
		return nil, errors.New("another program uses it")
	}
	return net.Listen("tcp", addr)
}

// behind returns the server that a listener stands for, or nil. e.mu is held.
func (e *Engine) behind(ln net.Listener) *url.URL {
	for _, p := range e.reversed {
		if p.ln == ln {
			return p.u
		}
	}
	return nil
}

// forServer makes a request that was sent to a port of this machine one to the
// server behind it, and returns its path.
func (s *session) forServer(raw []byte, req *http.Request) ([]byte, string) {
	path := req.URL.RequestURI()
	if strings.HasPrefix(path, "/") {
		path = s.base.EscapedPath() + path
	}
	here, there := "http://"+req.Host, s.base.Scheme+"://"+s.base.Host
	set := func(name, value string) {
		raw = editHeader(raw, []*rules.Rule{{Op: "set", Field: name, Value: value}})
		req.Header.Set(name, value)
	}
	set("Host", s.base.Host)
	req.Header.Del("Host") // where net/http does not keep it
	for _, name := range []string{"Origin", "Referer"} {
		if rest, ok := strings.CutPrefix(req.Header.Get(name), here); ok && (rest == "" || rest[0] == '/') {
			set(name, there+rest)
		}
	}
	s.here, req.Host = here, s.base.Host
	return raw, path
}

// cookieHere makes a cookie of the server one for the port: without a domain,
// with the path as the client knows it, and also for plain HTTP.
func cookieHere(v, base string) string {
	parts := strings.Split(strings.TrimSpace(v), ";")
	out := parts[:1]
	for _, p := range parts[1:] {
		name, value, _ := strings.Cut(strings.TrimSpace(p), "=")
		switch name = strings.ToLower(name); {
		case name == "domain", name == "secure", name == "samesite" && strings.EqualFold(value, "none"): // that needs Secure
			continue
		case name == "path" && base != "" && (value == base || strings.HasPrefix(value, base+"/")):
			p = " Path=/" + strings.TrimPrefix(value[len(base):], "/")
		}
		out = append(out, p)
	}
	return strings.Join(out, ";")
}

// fromServer changes the header of an answer so that the client stays with the
// port: where it is sent to, and for whom it keeps cookies.
func (s *session) fromServer(raw []byte) []byte {
	if s.base == nil {
		return raw
	}
	base, path := s.base.String(), s.base.EscapedPath()
	lines := bytes.SplitAfter(raw, []byte("\n"))
	for i, line := range lines {
		name, value, ok := strings.Cut(string(line), ":")
		if !ok || i == 0 {
			continue
		}
		switch strings.ToLower(strings.TrimSpace(name)) {
		case "location", "content-location":
			value = strings.TrimSpace(value)
			if rest, ok := strings.CutPrefix(value, base); ok && (rest == "" || strings.IndexByte("/?#", rest[0]) >= 0) {
				lines[i] = []byte(name + ": " + s.here + rest + "\r\n")
			} else if path != "" && (value == path || strings.HasPrefix(value, path+"/")) {
				lines[i] = []byte(name + ": /" + strings.TrimPrefix(value[len(path):], "/") + "\r\n")
			}
		case "set-cookie":
			lines[i] = []byte(name + ": " + cookieHere(value, path) + "\r\n")
		}
	}
	return bytes.Join(lines, nil)
}
