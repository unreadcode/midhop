// Package rules changes chosen requests on their way: it answers them from a
// local file, or edits header fields. Bodies are never touched, so streaming
// stays intact.
package rules

import (
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"net/textproto"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"

	"shunt/internal/home"
)

// Kinds of rules.
const (
	MapLocal = "map_local"
	Header   = "header"
)

// Rule is one line of the user's list. The first matching MapLocal answers;
// every matching Header rule applies, in order.
type Rule struct {
	Name   string `json:"name"`
	On     bool   `json:"on"`
	Kind   string `json:"kind"`
	Method string `json:"method,omitempty"` // empty for any
	URL    string `json:"url"`              // "*" stands for any text

	// MapLocal
	File   string `json:"file,omitempty"`
	Status int    `json:"status,omitempty"` // 0 means 200
	Type   string `json:"type,omitempty"`   // empty: by the file's name

	// Header
	Response bool   `json:"response,omitempty"` // edit the response, not the request
	Op       string `json:"op,omitempty"`       // set, add or remove
	Field    string `json:"field,omitempty"`
	Value    string `json:"value,omitempty"`
}

// fixed fields describe the framing or the connection. Changing them would
// break the message, not alter it.
var fixed = map[string]bool{
	"Connection": true, "Content-Length": true, "Expect": true, "Keep-Alive": true, "Proxy-Connection": true,
	"Te": true, "Trailer": true, "Transfer-Encoding": true, "Upgrade": true,
}

func (r *Rule) check() error {
	if strings.TrimSpace(r.URL) == "" {
		return errors.New("the address is empty")
	}
	switch r.Kind {
	case MapLocal:
		if !filepath.IsAbs(r.File) {
			return errors.New("the file needs its full path")
		}
		// 1xx, 204 and 304 have no content that a file could supply.
		if r.Status != 0 && (r.Status < 200 || r.Status > 599 || r.Status == 204 || r.Status == 304) {
			return fmt.Errorf("status %d cannot carry a file", r.Status)
		}
		if !validValue(r.Type) {
			return errors.New("the content type holds a character that is not allowed")
		}
	case Header:
		if r.Op != "set" && r.Op != "add" && r.Op != "remove" {
			return fmt.Errorf("unknown operation %q", r.Op)
		}
		if !validName(r.Field) {
			return fmt.Errorf("%q is not a header name", r.Field)
		}
		name := textproto.CanonicalMIMEHeaderKey(r.Field)
		if fixed[name] || name == "Host" && (r.Response || r.Op != "set") {
			return fmt.Errorf("%s cannot be changed this way", name)
		}
		if !validValue(r.Value) {
			return errors.New("the value holds a character that is not allowed")
		}
	default:
		return fmt.Errorf("unknown kind %q", r.Kind)
	}
	return nil
}

func validName(s string) bool {
	for i := range len(s) {
		c := s[i]
		if c <= ' ' || c >= 127 || strings.IndexByte(`"(),/:;<=>?@[\]{}`, c) >= 0 {
			return false
		}
	}
	return s != ""
}

func validValue(s string) bool {
	for i := range len(s) {
		if c := s[i]; c < ' ' && c != '\t' || c == 127 {
			return false
		}
	}
	return true
}

// Set is the current list. The zero value is empty and not kept on disk.
type Set struct {
	path string
	mu   sync.Mutex // held while writing
	list atomic.Pointer[[]Rule]
}

// Load reads the list kept in dir.
func Load(dir string) (*Set, error) {
	s := &Set{path: filepath.Join(dir, "rules.json")}
	b, err := os.ReadFile(s.path)
	if errors.Is(err, fs.ErrNotExist) {
		return s, nil
	}
	if err != nil {
		return nil, err
	}
	var list []Rule
	if err := json.Unmarshal(b, &list); err != nil {
		return nil, fmt.Errorf("%s: %w", s.path, err)
	}
	s.list.Store(&list)
	return s, nil
}

// All returns the list. It must not be changed.
func (s *Set) All() []Rule {
	if s == nil {
		return nil
	}
	if l := s.list.Load(); l != nil {
		return *l
	}
	return nil
}

// Replace checks, keeps and applies a new list.
func (s *Set) Replace(list []Rule) error {
	for i := range list {
		if err := list[i].check(); err != nil {
			return fmt.Errorf("rule %d (%s): %w", i+1, list[i].Name, err)
		}
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.path != "" {
		b, err := json.MarshalIndent(list, "", "  ")
		if err != nil {
			return err
		}
		if err := home.WriteAtomic(s.path, b); err != nil {
			return err
		}
	}
	s.list.Store(&list)
	return nil
}

// Hit is what applies to one request.
type Hit struct {
	Local     *Rule // answers instead of the server, or nil
	Req, Resp []*Rule
	RuleNames []string
}

// Match finds the rules for a request.
func (s *Set) Match(method, url string) (h Hit) {
	list := s.All()
	if len(list) == 0 {
		return h
	}
	url = plainPort(url)
	bare, _, _ := strings.Cut(url, "?")
	for i := range list {
		r := &list[i]
		if !r.On || r.Method != "" && !strings.EqualFold(r.Method, method) || !r.covers(url, bare) {
			continue
		}
		switch {
		case r.Kind == MapLocal && h.Local != nil:
			continue
		case r.Kind == MapLocal:
			h.Local = r
		case r.Response:
			h.Resp = append(h.Resp, r)
		default:
			h.Req = append(h.Req, r)
		}
		h.RuleNames = append(h.RuleNames, r.title())
	}
	return h
}

func (r *Rule) title() string {
	if r.Name != "" {
		return r.Name
	}
	return r.URL
}

// covers compares with and without the query, so that an address without one
// covers the page whatever its parameters are.
func (r *Rule) covers(url, bare string) bool {
	p := r.URL
	if !strings.HasPrefix(p, "*") {
		own, host, path := split(p)
		scheme, _, _ := strings.Cut(url, "://")
		if own == "" {
			_, url, _ = strings.Cut(url, "://")
			_, bare, _ = strings.Cut(bare, "://")
		} else {
			scheme, own = strings.ToLower(own), strings.ToLower(own)+"://"
		}
		if path == "" && !strings.HasSuffix(host, "*") {
			path = "/"
		}
		// What follows a star may belong to the path, where the case counts.
		fixed, rest, star := strings.Cut(host, "*")
		if fixed = strings.ToLower(fixed); star {
			rest = "*" + rest
		}
		p = own + trimPort(scheme, fixed+rest) + path
	}
	return glob(p, url) || glob(p, bare)
}

// MayMap reports whether some address on a host could be answered locally, so
// that it is worth going on although the server cannot be reached.
func (s *Set) MayMap(host string) bool {
	for _, r := range s.All() {
		if !r.On || r.Kind != MapLocal {
			continue
		}
		_, p, _ := split(r.URL)
		if strings.Contains(p, "*") || strings.EqualFold(p, host) || strings.HasPrefix(strings.ToLower(p), strings.ToLower(host)+":") {
			return true
		}
	}
	return false
}

// split cuts an address, or a pattern for one, into its parts. Only what comes
// before the path can be a scheme.
func split(url string) (scheme, host, path string) {
	if i := strings.Index(url, "://"); i >= 0 && !strings.ContainsAny(url[:i], "/?") {
		scheme, url = url[:i], url[i+3:]
	}
	if i := strings.IndexAny(url, "/?"); i >= 0 {
		return scheme, url[:i], url[i:]
	}
	return scheme, url, ""
}

func trimPort(scheme, host string) string {
	if scheme == "https" || scheme == "wss" {
		return strings.TrimSuffix(host, ":443")
	}
	return strings.TrimSuffix(host, ":80")
}

// plainPort drops the port that the scheme implies.
func plainPort(url string) string {
	scheme, host, path := split(url)
	if scheme == "" {
		return url
	}
	return scheme + "://" + strings.ToLower(trimPort(scheme, host)) + path
}

// glob matches s against a pattern in which "*" stands for any text.
func glob(p, s string) bool {
	first, rest, star := strings.Cut(p, "*")
	if !star {
		return p == s
	}
	if !strings.HasPrefix(s, first) {
		return false
	}
	s = s[len(first):]
	for {
		part, next, more := strings.Cut(rest, "*")
		if !more {
			return strings.HasSuffix(s, part)
		}
		i := strings.Index(s, part)
		if i < 0 {
			return false
		}
		s, rest = s[i+len(part):], next
	}
}
