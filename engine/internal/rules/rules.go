// Package rules says which requests are to be changed on their way, and how:
// answered from a local file, sent elsewhere, blocked, slowed, edited, or held
// for the user.
package rules

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"net/textproto"
	neturl "net/url"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"sync/atomic"

	"midhop/internal/home"
	"midhop/internal/script"
)

// Kinds of rules.
const (
	MapLocal  = "map_local"  // answer from a file
	MapRemote = "map_remote" // send to another address
	Block     = "block"      // answer with an error, or not at all
	Slow      = "slow"       // delay the request, limit the speed of the response
	NoCache   = "no_cache"   // make the server send everything again
	Header    = "header"     // edit a header field
	Body      = "body"       // edit the content
	Script    = "script"     // run the user's JavaScript on it
	Pause     = "breakpoint" // hold the request or the response for the user
)

// Rule is one line of the user's list. Of the matching MapLocal, MapRemote
// and Block rules the first one decides where the answer comes from, and so
// does the first Slow rule how fast; every matching Header, Body, Script
// and NoCache rule applies, in order.
type Rule struct {
	Name   string `json:"name"`
	On     bool   `json:"on"`
	Kind   string `json:"kind"`
	Method string `json:"method,omitempty"` // empty for any
	URL    string `json:"url"`              // "*" stands for any text

	// MapLocal, and Status also for Block
	File   string `json:"file,omitempty"`
	Status int    `json:"status,omitempty"` // 0 means 200, or for Block to hang up
	Type   string `json:"type,omitempty"`   // empty: by the file's name

	// MapRemote: an address without a path keeps the path and the query of the
	// request. A "*" at its end stands for what the one at the end of URL
	// matched.
	To string `json:"to,omitempty"`

	// Slow
	Delay int `json:"delay_ms,omitempty"`
	Rate  int `json:"rate_kbs,omitempty"` // 1000 bytes per second; 0 for no limit

	// Header and Body
	Response bool   `json:"response,omitempty"` // edit the response, not the request
	Op       string `json:"op,omitempty"`       // Header: set, add or remove. Pause: request, response or both
	Field    string `json:"field,omitempty"`
	Value    string `json:"value,omitempty"`

	// Body: every place that matches Find becomes Value. Without Find, Value
	// becomes the whole content.
	Find   string `json:"find,omitempty"`
	Regexp bool   `json:"regexp,omitempty"`
	re     *regexp.Regexp

	// Script
	Script string `json:"script,omitempty"`
	prog   *script.Script
}

// Program returns what a Script rule runs, and nil for any other rule.
func (r *Rule) Program() *script.Script { return r.prog }

// Title names the rule for the user.
func (r *Rule) Title() string {
	if r.Name != "" {
		return r.Name
	}
	return r.URL
}

// Rewrite returns the new content for a Body rule, which must not exceed
// limit.
func (r *Rule) Rewrite(body []byte, limit int) ([]byte, error) {
	switch {
	case r.Find == "":
		return []byte(r.Value), nil
	case r.re != nil:
		// One match after the other, so that the result stays within the limit.
		var out []byte
		at := 0
		for _, m := range r.re.FindAllSubmatchIndex(body, limit) {
			out = r.re.Expand(append(out, body[at:m[0]]...), []byte(r.Value), body, m)
			if at = m[1]; len(out)+len(body)-at > limit {
				return nil, errTooLong
			}
		}
		body = append(out, body[at:]...)
	default:
		n := bytes.Count(body, []byte(r.Find))
		if len(body)+n*(len(r.Value)-len(r.Find)) > limit {
			return nil, errTooLong
		}
		body = bytes.ReplaceAll(body, []byte(r.Find), []byte(r.Value))
	}
	if len(body) > limit {
		return nil, errTooLong
	}
	return body, nil
}

var errTooLong = errors.New("the new content is too large")

// ValidField reports whether a header field may have this name and value.
func ValidField(name, value string) bool { return validName(name) && validValue(value) }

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
	case MapRemote:
		if _, err := r.target(strings.Repeat("x", strings.Count(r.URL, "*"))); err != nil {
			return err
		}
	case Block:
		if r.Status != 0 && (r.Status < 200 || r.Status > 599 || r.Status == 204 || r.Status == 304) {
			return fmt.Errorf("status %d cannot be used to block", r.Status)
		}
	case Slow:
		if r.Delay < 0 || r.Delay > maxDelay || r.Rate < 0 {
			return fmt.Errorf("the delay must be between 0 and %d ms, and the speed not negative", maxDelay)
		}
	case NoCache:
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
	case Body:
		if r.Regexp && r.Find != "" {
			re, err := regexp.Compile(r.Find)
			if err != nil {
				return err
			}
			r.re = re
		}
	case Script:
		prog, err := script.Compile(r.Script)
		if err != nil {
			return err
		}
		r.prog = prog
	case Pause:
		if r.Op != "request" && r.Op != "response" && r.Op != "both" {
			return fmt.Errorf("unknown stage %q", r.Op)
		}
	default:
		return fmt.Errorf("unknown kind %q", r.Kind)
	}
	return nil
}

const maxDelay = 120_000

// target returns the address that takes the place of a matching one.
func (r *Rule) target(full string) (string, error) {
	to := strings.TrimSpace(r.To)
	if !strings.Contains(to, "://") {
		to = "https://" + to
	}
	scheme, host, path := split(to)
	scheme = strings.ToLower(scheme)
	if scheme == "ws" || scheme == "wss" {
		scheme = "http" + scheme[2:]
	}
	if u, err := neturl.Parse(scheme + "://" + host); err != nil || u.Hostname() == "" || u.User != nil || scheme != "http" && scheme != "https" {
		return "", fmt.Errorf("%q is not an address to send requests to", r.To)
	}
	_, _, own := split(full)
	page, query, _ := strings.Cut(own, "?")
	if query != "" {
		query = "?" + query
	}
	switch before, star := strings.CutSuffix(path, "*"); {
	case path == "":
		path = own
	case star:
		if !strings.HasSuffix(r.URL, "*") {
			return "", errors.New(`the new address may only end in "*" if the old one does`)
		}
		rest := r.rest(page)
		if strings.HasSuffix(before, "/") {
			rest = strings.TrimPrefix(rest, "/")
		}
		path = before + rest + query
	case !strings.Contains(path, "?"):
		path += query
	}
	if !strings.HasPrefix(path, "/") {
		path = "/" + path
	}
	return scheme + "://" + host + path, nil
}

// rest returns what the "*" at the end of the pattern stands for. page is the
// path of an address without the query.
func (r *Rule) rest(page string) string {
	p := strings.TrimSuffix(r.URL, "*")
	_, _, p = split(p)
	// Only the text after the last star before it tells where it starts.
	p = p[strings.LastIndex(p, "*")+1:]
	if i := strings.Index(page, p); i >= 0 {
		return page[i+len(p):]
	}
	return strings.TrimPrefix(page, "/")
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
	for i := range list {
		// One rule that was edited by hand must not keep the engine from
		// starting, nor do something else than it says.
		if err := list[i].check(); err != nil {
			list[i].On = false
		}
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
	Local     *Rule  // answers instead of the server, or nil
	Block     *Rule  // refuses to answer, or nil
	To        string // the address to use instead, or empty
	Slow      *Rule  // or nil
	Req, Resp []*Rule
	// These need the whole message.
	ReqBody, RespBody []*Rule
	HoldReq, HoldResp *Rule
	RuleNames         []string
}

// What a NoCache rule stands for.
var noCacheReq = []*Rule{
	{Op: "remove", Field: "If-Modified-Since"}, {Op: "remove", Field: "If-None-Match"},
	{Op: "set", Field: "Cache-Control", Value: "no-cache"}, {Op: "set", Field: "Pragma", Value: "no-cache"},
}
var noCacheResp = []*Rule{
	{Op: "remove", Field: "Expires"}, {Op: "remove", Field: "Last-Modified"}, {Op: "remove", Field: "ETag"},
	{Op: "set", Field: "Cache-Control", Value: "no-store"},
}

// Match finds the rules for a request.
func (s *Set) Match(method, url string) (h Hit) {
	list := s.All()
	if len(list) == 0 {
		return h
	}
	full, decided := url, false
	url = plainPort(url)
	bare, _, _ := strings.Cut(url, "?")
	for i := range list {
		r := &list[i]
		if !r.On || r.Method != "" && !strings.EqualFold(r.Method, method) || !r.covers(url, bare) {
			continue
		}
		switch {
		case r.Kind == MapLocal || r.Kind == MapRemote || r.Kind == Block:
			if decided {
				continue
			}
			switch r.Kind {
			case MapLocal:
				h.Local = r
			case Block:
				h.Block = r
			case MapRemote:
				to, err := r.target(full)
				if err != nil {
					continue // cannot happen, it was checked
				}
				h.To = to
				if u, err := neturl.Parse(to); err == nil {
					// Rules that come after may still name another host.
					h.Req = append(h.Req, &Rule{Op: "set", Field: "Host", Value: u.Host})
				}
			}
			decided = true
		case r.Kind == Slow && h.Slow != nil:
			continue
		case r.Kind == Slow:
			h.Slow = r
		case r.Kind == NoCache:
			h.Req, h.Resp = append(h.Req, noCacheReq...), append(h.Resp, noCacheResp...)
		// These are named once they have changed something.
		case r.Kind == Body:
			if r.Response {
				h.RespBody = append(h.RespBody, r)
			} else {
				h.ReqBody = append(h.ReqBody, r)
			}
			continue
		case r.Kind == Script:
			if r.prog.OnRequest {
				h.ReqBody = append(h.ReqBody, r)
			}
			if r.prog.OnResponse {
				h.RespBody = append(h.RespBody, r)
			}
			continue
		case r.Kind == Pause:
			if r.Op != "response" && h.HoldReq == nil {
				h.HoldReq = r
			}
			if r.Op != "request" && h.HoldResp == nil {
				h.HoldResp = r
			}
			continue
		case r.Response:
			h.Resp = append(h.Resp, r)
		default:
			h.Req = append(h.Req, r)
		}
		h.RuleNames = append(h.RuleNames, r.Title())
	}
	return h
}

// covers compares with and without the query, so that an address without one
// covers the page whatever its parameters are.
func (r *Rule) covers(url, bare string) bool {
	own, host, path := split(r.URL)
	if strings.HasPrefix(r.URL, "*") && path == "" && own == "" {
		return glob(r.URL, url) || glob(r.URL, bare) // text anywhere in the address
	}
	scheme, urlHost, full := split(url)
	_, _, page := split(bare)
	if own != "" && !glob(webScheme(own), scheme) {
		return false
	}
	switch {
	case path == "" && strings.HasSuffix(host, "*"):
		path = "*"
	case path == "":
		path = "/"
	case host == "*":
		path = "*" + path // "*/users" is any address that ends this way
	}
	// Any other star in the host does not reach into the path, where other addresses
	// may be mentioned.
	return glob(trimPort(scheme, strings.ToLower(host)), urlHost) && (glob(path, full) || glob(path, page))
}

// MayAnswer reports whether some address on a host could be answered without
// its server, so that it is worth going on although that cannot be reached.
func (s *Set) MayAnswer(host string) bool {
	for _, r := range s.All() {
		if !r.On || r.Kind != MapLocal && r.Kind != MapRemote && r.Kind != Block {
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
	if path == "" {
		path = "/"
	}
	scheme = webScheme(scheme)
	return scheme + "://" + strings.ToLower(trimPort(scheme, host)) + path
}

// webScheme gives WebSockets the scheme that their request is made with.
func webScheme(s string) string {
	switch s = strings.ToLower(s); s {
	case "ws":
		return "http"
	case "wss":
		return "https"
	}
	return s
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
