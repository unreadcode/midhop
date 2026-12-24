// Package sysproxy borrows the system proxy settings and always gives them
// back.
package sysproxy

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"maps"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"sort"
	"strings"
	"time"

	"midhop/internal/dial"
	"midhop/internal/engine"
	"midhop/internal/home"
)

// Entry is one proxy setting, for example "web proxy of Wi-Fi".
type Entry struct {
	On     bool   `json:"on"`
	Value  string `json:"value,omitempty"` // host:port, or a PAC URL
	Scheme string `json:"scheme"`          // http, https, socks5 or pac
	Auth   bool   `json:"auth,omitempty"`
}

func (e Entry) same(o Entry) bool {
	return e.On == o.On && (!e.On || strings.EqualFold(e.Value, o.Value))
}

// State maps a setting's name to its value.
type State map[string]Entry

// Backend reads and writes the operating system's settings.
type Backend interface {
	Get() (State, error)
	Set(State) error // changes only the entries given
}

// Takeover returns the entries to write so that HTTP and HTTPS go to addr.
func Takeover(cur State, addr string) State {
	out := State{}
	for k, e := range cur {
		switch e.Scheme {
		case "http", "https":
			out[k] = Entry{On: true, Value: addr, Scheme: e.Scheme}
		default: // SOCKS and PAC would compete with the HTTP proxy
			out[k] = Entry{Value: e.Value, Scheme: e.Scheme}
		}
	}
	return out
}

// Upstream finds the proxy that was active before the takeover.
func Upstream(cur State) (string, error) {
	found := map[string]string{}
	cur = expand(cur)
	for _, k := range keys(cur) {
		e := cur[k]
		if !e.On || e.Value == "" {
			continue
		}
		if e.Auth {
			return "", fmt.Errorf("the system proxy %s needs a password; pass it with --upstream", e.Value)
		}
		if found[e.Scheme] == "" {
			found[e.Scheme] = e.Value
		}
	}
	switch {
	case found["pac"] != "":
		return "", fmt.Errorf("the system uses a PAC file (%s); choose the upstream with --upstream", found["pac"])
	case found["https"] != "":
		return "http://" + found["https"], nil
	case found["http"] != "":
		return "http://" + found["http"], nil
	case found["socks5"] != "":
		return "socks5://" + found["socks5"], nil
	}
	return "direct", nil
}

// expand splits WinINet's "http=a:1;https=b:2;socks=c:3" form.
func expand(in State) State {
	out := State{}
	for k, e := range in {
		if !strings.Contains(e.Value, "=") || e.Scheme == "pac" {
			out[k] = e
			continue
		}
		for _, part := range strings.FieldsFunc(e.Value, func(r rune) bool { return r == ';' || r == ' ' }) {
			name, v, _ := strings.Cut(part, "=")
			if name = strings.ToLower(name); name == "socks" {
				name = "socks5"
			}
			v = strings.TrimPrefix(strings.TrimPrefix(v, "http://"), "socks://")
			out[k+"/"+name] = Entry{On: e.On, Value: v, Scheme: name}
		}
	}
	return out
}

func keys(s State) []string {
	ks := make([]string, 0, len(s))
	for k := range s {
		ks = append(ks, k)
	}
	sort.Strings(ks)
	return ks
}

// Journal records a takeover. It exists exactly as long as the settings may
// need to be given back.
type Journal struct {
	ID      string    `json:"id"`
	Addr    string    `json:"addr"`
	Started time.Time `json:"started"`
	Orig    State     `json:"orig"`
	Ours    State     `json:"ours"`
}

// Path returns the journal file.
func Path(dir string) string { return filepath.Join(dir, "sysproxy.json") }

// Load reads the journal, or returns nil if there is none.
func Load(dir string) (*Journal, error) {
	b, err := os.ReadFile(Path(dir))
	if errors.Is(err, fs.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	j := new(Journal)
	if err := json.Unmarshal(b, j); err != nil {
		return nil, fmt.Errorf("damaged journal %s: %w", Path(dir), err)
	}
	return j, nil
}

func (j *Journal) save(dir string) error {
	data, err := json.MarshalIndent(j, "", "  ")
	if err != nil {
		return err
	}
	return home.WriteAtomic(Path(dir), data)
}

// Take journals the change, then applies and verifies it.
func Take(b Backend, dir, id, addr string) error {
	cur, err := b.Get()
	if err != nil {
		return err
	}
	if len(cur) == 0 {
		return errors.New("no network service to configure")
	}
	for _, e := range cur {
		if e.On && e.Auth {
			return errors.New("the system proxy stores a password, which could not be restored later; turn it off first")
		}
	}
	j := Journal{ID: id, Addr: addr, Started: time.Now(), Orig: cur, Ours: Takeover(cur, addr)}
	if err := j.save(dir); err != nil {
		return err
	}
	err = write(b, cur, j.Ours)
	if err == nil {
		var now State
		if now, err = b.Get(); err == nil && !Holds(now, j.Ours) {
			err = errors.New("the system did not keep the new proxy settings")
		}
	}
	if err != nil {
		_, rerr := Rollback(b, dir, id)
		return errors.Join(err, rerr)
	}
	return nil
}

// Extend takes over the network services that appeared since Take, such as an
// Ethernet adapter that was plugged in, and returns their names. A service
// that brings a proxy of its own is left alone: its traffic may need that
// proxy, which is not the upstream in use. If it fails, the takeover stays as
// it was.
func Extend(b Backend, dir, id string) ([]string, error) {
	j, err := Load(dir)
	if err != nil || j == nil || j.ID != id {
		return nil, err
	}
	now, err := b.Get()
	if err != nil {
		return nil, err
	}
	if !Holds(now, j.Ours) {
		return nil, nil // someone else is changing the settings
	}
	orig := added(now, j)
	if len(orig) == 0 {
		return nil, nil
	}
	ours := Takeover(orig, j.Addr)
	wider := *j
	wider.Orig, wider.Ours = maps.Clone(j.Orig), maps.Clone(j.Ours)
	maps.Copy(wider.Orig, orig)
	maps.Copy(wider.Ours, ours)
	if err := wider.save(dir); err != nil {
		return nil, err
	}
	err = write(b, now, ours)
	if err == nil {
		if now, err = b.Get(); err == nil && !Holds(now, ours) {
			err = errors.New("the system did not keep the new proxy settings")
		}
	}
	if err != nil {
		return nil, errors.Join(err, undo(b, dir, j, orig, ours))
	}
	var names []string
	for _, k := range keys(orig) {
		if n := service(k); !slices.Contains(names, n) {
			names = append(names, n)
		}
	}
	return names, nil
}

// undo gives back a failed extension and returns to the journal before it.
// That journal is only written once the settings are back.
func undo(b Backend, dir string, before *Journal, orig, ours State) error {
	now, err := b.Get()
	if err != nil {
		return err
	}
	plan, _ := Plan(now, &Journal{Orig: orig, Ours: ours}, listening)
	if len(plan) > 0 {
		if err := b.Set(plan); err != nil {
			return err
		}
	}
	return before.save(dir)
}

// added returns the entries of services the journal does not know and that may
// be taken over.
func added(now State, j *Journal) State {
	known, foreign := map[string]bool{}, map[string]bool{}
	for _, e := range j.Orig {
		if e.On {
			known[strings.ToLower(e.Value)] = true
		}
	}
	out := State{}
	for k, e := range now {
		if _, ok := j.Ours[k]; ok {
			continue
		}
		if e.On && strings.EqualFold(e.Value, j.Addr) {
			e.On = false // left from an earlier takeover; never give this back
		}
		if e.On && (e.Auth || !known[strings.ToLower(e.Value)]) {
			foreign[service(k)] = true
		}
		out[k] = e
	}
	maps.DeleteFunc(out, func(k string, _ Entry) bool { return foreign[service(k)] })
	return out
}

// service is the part of a setting's name before the kind.
func service(key string) string {
	if i := strings.LastIndex(key, "/"); i >= 0 {
		return key[:i]
	}
	return key
}

// write sets only what differs. Each entry takes several processes on macOS,
// and until all are done the takeover is incomplete.
func write(b Backend, cur, want State) error {
	diff := State{}
	for k, e := range want {
		if !cur[k].same(e) {
			diff[k] = e
		}
	}
	if len(diff) == 0 {
		return nil
	}
	return b.Set(diff)
}

// Holds reports whether every entry we set is still in place.
func Holds(now, ours State) bool {
	for k, o := range ours {
		if n, ok := now[k]; ok && !n.same(o) {
			return false
		}
	}
	return true
}

// Plan decides what to write back. An entry that no longer holds our value
// belongs to someone else and is left alone. An original that points at a
// local port nobody listens on is turned off, because restoring it would cut
// the user off.
func Plan(now State, j *Journal, alive func(hostport string) bool) (State, []string) {
	out, notes := State{}, []string{}
	for _, k := range keys(j.Ours) {
		n, ok := now[k]
		if !ok || !n.same(j.Ours[k]) {
			notes = append(notes, k+": changed by someone else, left alone")
			continue
		}
		o := j.Orig[k]
		if o.same(n) {
			continue
		}
		if hp := localEndpoint(o); o.On && hp != "" && !alive(hp) {
			o.On = false
			notes = append(notes, k+": original "+o.Value+" is no longer running, turned off")
		} else {
			notes = append(notes, k+": restored")
		}
		out[k] = o
	}
	return out, notes
}

func localEndpoint(e Entry) string {
	hp := e.Value
	if e.Scheme != "pac" && strings.Contains(hp, "=") {
		for _, p := range expand(State{"": e}) {
			if h := localEndpoint(p); h != "" {
				return h
			}
		}
		return ""
	}
	if e.Scheme == "pac" {
		u, err := url.Parse(e.Value)
		if err != nil || u.Host == "" {
			return ""
		}
		if hp = u.Host; u.Port() == "" {
			hp = net.JoinHostPort(u.Hostname(), "80")
		}
	}
	h, _, err := net.SplitHostPort(hp)
	if err != nil || !dial.IsLoopback(h) {
		return ""
	}
	return hp
}

func listening(hp string) bool {
	c, err := net.DialTimeout("tcp", hp, 500*time.Millisecond)
	if err == nil {
		c.Close()
	}
	return err == nil
}

// lateWrite is longer than one call of networksetup takes.
const lateWrite = 200 * time.Millisecond

// Rollback gives the settings back and removes the journal. With a non-empty
// id it only acts on that instance's journal.
func Rollback(b Backend, dir, id string) ([]string, error) {
	j, err := Load(dir)
	if err != nil || j == nil || (id != "" && j.ID != id) {
		return nil, err
	}
	// An engine that was killed while it took over may have left a write that
	// is still under way. So look again until nothing of ours is left.
	var notes []string
	for pass := range 4 {
		now, err := b.Get()
		if err != nil {
			return notes, err // keep the journal, so the next attempt can finish
		}
		plan, said := Plan(now, j, listening)
		if pass == 0 {
			notes = said // later ones only repeat it
		}
		if len(plan) > 0 {
			if err := b.Set(plan); err != nil {
				return notes, err
			}
		} else if pass > 0 {
			break
		} else {
			time.Sleep(lateWrite)
		}
	}
	if err := os.Remove(Path(dir)); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return notes, err
	}
	home.SyncDir(dir)
	return notes, nil
}

// Recover rolls back a takeover whose engine is gone.
func Recover(b Backend, dir string) ([]string, error) {
	j, err := Load(dir)
	if err != nil || j == nil {
		return nil, err
	}
	if Alive(j.Addr, j.ID) {
		return []string{"engine still running, nothing to do"}, nil
	}
	return Rollback(b, dir, j.ID)
}

// Alive asks whether the engine with this ID answers on addr. Unlike a
// process ID, this cannot be confused by reuse.
func Alive(addr, id string) bool {
	c := &http.Client{Timeout: 2 * time.Second, Transport: &http.Transport{Proxy: nil, DisableKeepAlives: true}}
	resp, err := c.Get("http://" + addr + engine.PingPath)
	if err != nil {
		return false
	}
	defer resp.Body.Close()
	b, _ := io.ReadAll(io.LimitReader(resp.Body, 64))
	return string(b) == id
}
