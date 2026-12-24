package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync"

	"midhop/internal/control"
	"midhop/internal/engine"
	"midhop/internal/home"
)

// settings keeps what the user chose in the app. "serve" uses it wherever no
// flag says otherwise.
type settings struct {
	path string
	mu   sync.Mutex
	now  control.Settings
}

func loadSettings(dir string) (*settings, error) {
	s := &settings{path: filepath.Join(dir, "settings.json"), now: control.Settings{Upstream: "auto", Passthrough: []string{}, ClientCerts: []engine.ClientCert{}, Reverse: []engine.Reverse{}}}
	b, err := os.ReadFile(s.path)
	if errors.Is(err, fs.ErrNotExist) {
		return s, nil
	}
	if err != nil {
		return nil, err
	}
	if err := json.Unmarshal(b, &s.now); err != nil {
		return nil, fmt.Errorf("%s: %w", s.path, err)
	}
	return s, nil
}

func (s *settings) Get() control.Settings {
	s.mu.Lock()
	defer s.mu.Unlock()
	out := s.now
	// Decoding into these would write to the ones in use.
	out.Passthrough, out.ClientCerts = slices.Clone(out.Passthrough), slices.Clone(out.ClientCerts)
	out.Reverse = slices.Clone(out.Reverse)
	return out
}

// Set applies new settings to a running engine and keeps them if they work.
func (s *settings) Set(in control.Settings, t *takeover, e *engine.Engine) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	in.Upstream = strings.TrimSpace(in.Upstream)
	if in.Upstream == "" {
		in.Upstream = "auto"
	}
	hosts := []string{}
	for _, h := range in.Passthrough {
		if h = strings.TrimSpace(h); h == "" {
			continue
		}
		if !isHost(h) {
			return fmt.Errorf("%q is not a host name", h)
		}
		hosts = append(hosts, h)
	}
	in.Passthrough = hosts
	certs := []engine.ClientCert{}
	for _, c := range in.ClientCerts {
		c = engine.ClientCert{Host: strings.TrimSpace(c.Host), Cert: strings.TrimSpace(c.Cert), Key: strings.TrimSpace(c.Key)}
		if c == (engine.ClientCert{}) {
			continue
		}
		if err := checkCertHost(c.Host); err != nil {
			return err
		}
		// A file that is gone is no reason to refuse the other settings.
		if err := c.Check(); err != nil && !slices.Contains(s.now.ClientCerts, c) {
			return err
		}
		certs = append(certs, c)
	}
	in.ClientCerts = certs
	reverse := []engine.Reverse{}
	for _, r := range in.Reverse {
		if r.Port == 0 && strings.TrimSpace(r.To) == "" {
			continue
		}
		r, err := r.Clean()
		if err != nil {
			return err
		}
		reverse = append(reverse, r)
	}
	in.Reverse = reverse
	for r, err := range e.SetReverse(reverse) {
		// One that did not work before is no reason to refuse the others.
		if !slices.Contains(s.now.Reverse, r) {
			e.SetReverse(s.now.Reverse)
			return err
		}
	}
	// An upstream that is down is no reason to refuse the other settings,
	// unless it is the new one.
	if err := t.SetUpstream(in.Upstream); err != nil && (in.Upstream != s.now.Upstream || errors.Is(err, engine.ErrUpstreamLoop)) {
		e.SetReverse(s.now.Reverse)
		return err
	}
	e.SetPassthrough(hosts)
	_ = e.SetClientCerts(certs) // reads the files again; checked above
	b, err := json.MarshalIndent(in, "", "  ")
	if err != nil {
		return err
	}
	if err := home.WriteAtomic(s.path, b); err != nil {
		return err
	}
	s.now = in
	return nil
}

func isHost(h string) bool { return !strings.ContainsAny(h, " \t,") && !strings.Contains(h, "://") }

// checkCertHost refuses "*": a certificate tells who the user is, so it is
// not for every server that asks.
func checkCertHost(h string) error {
	if strings.Trim(h, "*.") == "" || !isHost(h) {
		return fmt.Errorf("client certificate: %q is not a host name", h)
	}
	return nil
}

// parseReverse reads "9001=https://api.example.com".
func parseReverse(v string) (engine.Reverse, error) {
	port, to, ok := strings.Cut(v, "=")
	n, err := strconv.Atoi(port)
	if !ok || err != nil {
		return engine.Reverse{}, errors.New("use port=https://api.example.com")
	}
	return engine.Reverse{Port: n, To: to}.Clean()
}

// parseClientCert reads "host=cert.pem" or "host=cert.pem,key.pem".
func parseClientCert(v string) (engine.ClientCert, error) {
	host, files, _ := strings.Cut(v, "=")
	cert, key, _ := strings.Cut(files, ",")
	c := engine.ClientCert{Host: host}
	if err := checkCertHost(host); err != nil {
		return c, err
	}
	if cert == "" {
		return c, errors.New("use host=cert.pem,key.pem")
	}
	var err error
	if c.Cert, err = filepath.Abs(cert); err == nil && key != "" {
		c.Key, err = filepath.Abs(key)
	}
	return c, err
}
