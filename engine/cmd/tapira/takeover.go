package main

import (
	"context"
	"errors"
	"fmt"
	"net/url"
	"os"
	"sync"
	"time"

	"tapira/internal/dial"
	"tapira/internal/engine"
	"tapira/internal/sysproxy"
)

// takeover switches the system proxy to the engine and back while it runs.
type takeover struct {
	backend  sysproxy.Backend
	dir      string
	e        *engine.Engine
	auto     bool // follow the system's own proxy as the upstream
	guardian func(dir, id string) (*guard, error)

	op     sync.Mutex // held for a whole switch
	before *url.URL   // the system's own proxy at the last takeover

	mu    sync.Mutex // guards the fields below
	state string     // "off", "on" or "lost"
	g     *guard
	quit  chan struct{}
}

// State returns "off", "on", or "lost" if another program took the settings.
func (t *takeover) State() string {
	t.mu.Lock()
	defer t.mu.Unlock()
	if t.state == "" {
		return "off"
	}
	return t.state
}

func (t *takeover) set(state string) {
	t.mu.Lock()
	defer t.mu.Unlock()
	t.state = state
}

// Set switches the takeover on or off.
func (t *takeover) Set(on bool) error {
	t.op.Lock()
	defer t.op.Unlock()
	if !on {
		return t.off()
	}
	switch t.State() {
	case "on":
		return nil
	case "lost": // the user wants it back
		if err := t.off(); err != nil {
			return err
		}
	}
	return t.on()
}

func (t *takeover) on() error {
	if t.backend == nil {
		return errors.New("the system proxy is not supported here")
	}
	stale, err := recoverStale(t.backend, t.dir)
	if err != nil {
		return err
	}
	if j, err := sysproxy.Load(t.dir); err != nil {
		return err
	} else if j != nil {
		return fmt.Errorf("another engine at %s already manages the system proxy", j.Addr)
	}
	up, err := t.upstream(stale)
	if t.auto {
		if err != nil {
			return err
		}
		if err := t.e.SetUpstream(context.Background(), up); err != nil {
			return err
		}
	}
	t.before = up
	g, err := t.guardian(t.dir, t.e.ID)
	if err != nil {
		return fmt.Errorf("start guardian: %w", err)
	}
	if err := sysproxy.Take(t.backend, t.dir, t.e.ID, t.e.ClientAddr()); err != nil {
		g.stop()
		return err
	}
	quit := make(chan struct{})
	t.mu.Lock()
	t.state, t.g, t.quit = "on", g, quit
	t.mu.Unlock()
	fmt.Fprintln(os.Stderr, "tapira: system proxy taken over")
	go t.watch(g, quit)
	return nil
}

// SetUpstream follows a setting: "auto", "direct" or an address.
func (t *takeover) SetUpstream(setting string) error {
	t.op.Lock()
	defer t.op.Unlock()
	up, err := dial.Parse(setting)
	auto := setting == "auto"
	if auto {
		if up, err = t.before, nil; t.State() != "on" {
			up, err = nil, nil
			if t.backend != nil {
				up, err = t.upstream("")
			}
		}
	}
	if err != nil {
		return err
	}
	if err := t.e.SetUpstream(context.Background(), up); err != nil {
		return err
	}
	t.auto = auto
	return nil
}

func (t *takeover) upstream(stale string) (*url.URL, error) {
	cur, err := sysproxy.Active(t.backend, stale)
	if err != nil {
		return nil, err
	}
	up, err := sysproxy.Upstream(cur)
	if err != nil {
		return nil, err
	}
	return dial.Parse(up)
}

func (t *takeover) off() error {
	if t.State() == "off" {
		return nil
	}
	notes, err := sysproxy.Rollback(t.backend, t.dir, t.e.ID)
	printNotes(notes)
	if err != nil {
		return fmt.Errorf("give back the system proxy: %w", err)
	}
	t.mu.Lock()
	g := t.g
	close(t.quit)
	t.state, t.g, t.quit = "off", nil, nil
	t.mu.Unlock()
	// Wait for it: a guardian that lingers could undo the next takeover.
	g.stop()
	return nil
}

// watch replaces a guardian that died and notices when another program takes
// the settings. It also takes over network services that appear later.
func (t *takeover) watch(g *guard, quit chan struct{}) {
	tick := time.NewTicker(2 * time.Second)
	defer tick.Stop()
	w := sysproxy.NewWatch(t.backend)
	for {
		select {
		case <-quit:
			return
		case <-g.gone:
			next, err := t.replace(quit)
			if err != nil {
				fmt.Fprintln(os.Stderr, "tapira: guardian died and could not be restarted:", err)
				if err := t.Set(false); err != nil {
					fmt.Fprintln(os.Stderr, "tapira:", err)
				}
				return
			}
			if next == nil {
				return
			}
			g = next
			fmt.Fprintln(os.Stderr, "tapira: guardian restarted")
		case now := <-tick.C:
			if t.State() != "on" {
				continue
			}
			j, _ := sysproxy.Load(t.dir)
			if j == nil {
				continue
			}
			if !w.Lost(j.Ours, now) {
				if w.Added(j.Ours) {
					t.extend(quit)
				}
				continue
			}
			t.mu.Lock()
			if t.quit == quit {
				t.state = "lost"
			}
			t.mu.Unlock()
			fmt.Fprintln(os.Stderr, "tapira: another program changed the system proxy. Not fighting over it. "+
				"Turn off that program's \"system proxy guard\" and restart, or use \"tapira run\".")
		}
	}
}

// extend takes over new network services, unless the takeover ended.
func (t *takeover) extend(quit chan struct{}) {
	t.op.Lock()
	defer t.op.Unlock()
	select {
	case <-quit:
		return
	default:
	}
	names, err := sysproxy.Extend(t.backend, t.dir, t.e.ID)
	if err != nil {
		fmt.Fprintln(os.Stderr, "tapira: take over a new network service:", err)
	}
	for _, n := range names {
		fmt.Fprintf(os.Stderr, "tapira: system proxy taken over for %s too\n", n)
	}
}

// replace starts a new guardian, or returns nil if the takeover ended.
func (t *takeover) replace(quit chan struct{}) (*guard, error) {
	t.op.Lock()
	defer t.op.Unlock()
	select {
	case <-quit:
		return nil, nil
	default:
	}
	g, err := t.guardian(t.dir, t.e.ID)
	if err != nil {
		return nil, err
	}
	t.mu.Lock()
	t.g = g
	t.mu.Unlock()
	return g, nil
}

// recoverStale rolls back a takeover whose engine is gone and returns the
// address it had used.
func recoverStale(b sysproxy.Backend, dir string) (string, error) {
	j, err := sysproxy.Load(dir)
	if err != nil {
		return "", err
	}
	if j == nil {
		return "", nil
	}
	notes, err := sysproxy.Recover(b, dir)
	if err != nil {
		return "", fmt.Errorf("recover the previous takeover first: %w", err)
	}
	printNotes(notes)
	return j.Addr, nil
}
