package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"sync"

	"shunt/internal/control"
	"shunt/internal/engine"
	"shunt/internal/home"
)

// settings keeps what the user chose in the app. "serve" uses it wherever no
// flag says otherwise.
type settings struct {
	path string
	mu   sync.Mutex
	now  control.Settings
}

func loadSettings(dir string) (*settings, error) {
	s := &settings{path: filepath.Join(dir, "settings.json"), now: control.Settings{Upstream: "auto", Passthrough: []string{}}}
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
	return s.now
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
		if strings.ContainsAny(h, " \t,") || strings.Contains(h, "://") {
			return fmt.Errorf("%q is not a host name", h)
		}
		hosts = append(hosts, h)
	}
	in.Passthrough = hosts
	if err := t.SetUpstream(in.Upstream); err != nil {
		return err
	}
	e.SetPassthrough(hosts)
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
