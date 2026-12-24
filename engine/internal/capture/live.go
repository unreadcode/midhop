package capture

import (
	"cmp"
	"context"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync/atomic"
	"time"
	"unique"
)

// Summary is what a list shows about one record.
type Summary struct {
	ID        int64  `json:"id"`
	Start     int64  `json:"start_ms"` // Unix time
	Kind      string `json:"kind"`
	Method    string `json:"method,omitempty"`
	URL       string `json:"url"`
	Op        string `json:"op,omitempty"` // of GraphQL or JSON-RPC
	Proto     string `json:"proto,omitempty"`
	Status    int    `json:"status,omitempty"`
	GRPC      int    `json:"grpc,omitempty"`       // the status of a gRPC, gRPC-Web or Connect call that failed
	Fault     string `json:"fault,omitempty"`      // "failed" or "partial" if GraphQL or JSON-RPC reported errors
	FaultText string `json:"fault_text,omitempty"` // the first of them
	Type      string `json:"type,omitempty"`       // media type of the response
	ReqSize   int64  `json:"req_size"`
	RespSize  int64  `json:"resp_size"`
	FirstByte int64  `json:"first_byte_us,omitempty"`
	Duration  int64  `json:"duration_us"`
	Setup     *Setup `json:"setup,omitempty"`
	Done      bool   `json:"done"`
	Error     string `json:"error,omitempty"`
	App       string `json:"app,omitempty"`
	Changed   bool   `json:"changed,omitempty"` // by a rule
	Marked    bool   `json:"marked,omitempty"`  // by the user
	Held      bool   `json:"held,omitempty"`    // waits at a breakpoint
	Server    string `json:"server,omitempty"`
	Via       bool   `json:"via,omitempty"` // an upstream proxy, so that the server is not known
	appPath   string
}

// slot follows one record from memory to disk. Its state is replaced as a
// whole, so readers never hold up the traffic.
type slot struct {
	state  atomic.Pointer[state]
	marked atomic.Bool
}

// state is either a transaction in memory, or a summary and the place of the
// full record in the index.
type state struct {
	tx  *Tx
	sum Summary
	off int64
	n   int
	// gone marks an ID whose transaction was still running when an earlier
	// engine crashed.
	gone bool
}

type indexed struct {
	slot  *slot
	state *state
}

// snapshot copies the record as it is now, including stored body pieces.
func (t *Tx) snapshot() Record {
	t.mu.Lock()
	defer t.mu.Unlock()
	r := t.r
	t.fill(&r)
	r.Req.Extents, r.Req.Stored = slices.Clone(t.ext[0]), t.stored[0]
	r.Resp.Extents, r.Resp.Stored = slices.Clone(t.ext[1]), t.stored[1]
	if !t.ended {
		r.Duration = t.Since()
	}
	return r
}

func (t *Tx) summary() Summary {
	t.mu.Lock()
	defer t.mu.Unlock()
	r := t.r // without the body pieces
	t.fill(&r)
	if !t.ended {
		r.Duration = t.Since()
	}
	return r.summary(t.ended)
}

func (r *Record) summary(done bool) Summary {
	typ, _, _ := strings.Cut(HeaderValue(r.RespHeader, "Content-Type"), ";")
	s := Summary{
		ID: r.ID, Start: r.Start.UnixMilli(), Kind: r.Kind, Method: r.Method, URL: r.URL, Op: r.Op, Proto: r.Proto,
		Status: r.Status, Type: strings.ToLower(strings.TrimSpace(typ)), ReqSize: r.Req.Size, RespSize: r.Resp.Size,
		FirstByte: r.FirstByte, Duration: r.Duration, Setup: r.Setup, Done: done, Error: r.Error,
		App: r.App, appPath: r.AppPath, Changed: len(r.Rules) > 0, Held: r.Held != "",
		Server: r.Server, Via: r.Via != "", GRPC: r.grpcStatus(),
	}
	if f := r.Fault; f != nil {
		s.Fault = "failed"
		if f.Partial {
			s.Fault = "partial"
		}
		if len(f.Errors) > 0 {
			s.FaultText = f.Errors[0].Message
		}
	}
	return s
}

// grpcStatus is not 0 if a gRPC call failed. HTTP has 200 for it all the same.
// The status comes last, or in the header if there is nothing else.
func (r *Record) grpcStatus() int {
	if r.Call != nil {
		return r.Call.Code
	}
	v := HeaderValue(r.RespTrail, "Grpc-Status")
	if v == "" {
		v = HeaderValue(r.RespHeader, "Grpc-Status")
	}
	n, err := strconv.ParseUint(v, 10, 16)
	if err != nil {
		return 0
	}
	return int(n)
}

// GRPCMessage is what the server says about a gRPC call that failed.
func (r *Record) GRPCMessage() string {
	if r.Call != nil {
		return r.Call.Message
	}
	return grpcMessage(r.RespTrail + r.RespHeader)
}

// failed reports whether the request went wrong at any level.
func (s *Summary) failed() bool {
	return s.Error != "" || s.Status >= 400 || s.GRPC != 0 || s.Fault != ""
}

// pack makes the summary independent of the record, whose strings may be parts
// of a whole header, and shares what many summaries have in common.
func (s Summary) pack() Summary {
	for _, p := range []*string{&s.Kind, &s.Method, &s.Proto, &s.Type, &s.App, &s.appPath, &s.Server, &s.Op} {
		*p = unique.Make(*p).Value()
	}
	s.URL, s.Error, s.FaultText = strings.Clone(s.URL), strings.Clone(s.Error), strings.Clone(s.FaultText)
	return s
}

// HeaderValue finds the first field with the given name in a header block.
func HeaderValue(block, name string) string {
	for line := range strings.SplitSeq(block, "\n") {
		if k, v, ok := strings.Cut(line, ":"); ok && strings.EqualFold(k, name) {
			return strings.TrimSpace(v)
		}
	}
	return ""
}

// Filter selects records. The zero value selects all.
type Filter struct {
	After int64  // only records with a higher ID
	Terms []Term // all must hold, see Compile
	Only  string // names of kinds with commas between them, or empty
	Host  string // with the port, as Groups returns it, or empty
	Path  string // with everything below it, or empty; only with a host
	App   string // the name of a program, or empty

	// Marked selects marked records only, whatever After says: a mark is how
	// the user keeps something when clearing the list.
	Marked bool
	// Sort names a column, with a "-" in front for descending order. Empty
	// means oldest first.
	Sort string
}

// kinds groups what Filter.Only can name. A record has to be one of the named
// kinds in each group that has any, so "json,xml,4xx" is JSON or XML with a
// status of 4xx. An unknown name matches nothing.
var kinds = []map[string]func(*Summary) bool{
	{
		"http":  func(s *Summary) bool { return strings.HasPrefix(s.URL, "http:") },
		"https": func(s *Summary) bool { return strings.HasPrefix(s.URL, "https:") },
		"ws":    func(s *Summary) bool { return s.Kind == "websocket" },
		"sse":   func(s *Summary) bool { return s.Type == "text/event-stream" },
		"stream": func(s *Summary) bool {
			return s.Kind == "websocket" || s.Type == "text/event-stream" || strings.HasPrefix(s.Type, "application/grpc")
		},
	},
	{
		"h1": func(s *Summary) bool { return strings.HasPrefix(s.Proto, "HTTP/1") },
		"h2": func(s *Summary) bool { return strings.HasPrefix(s.Proto, "HTTP/2") },
	},
	{
		"json": ofClass("json"), "xml": ofClass("xml"), "text": ofClass("text"), "html": ofClass("html"),
		"js": ofClass("js"), "image": ofClass("image"), "media": ofClass("media"), "binary": ofClass("binary"),
	},
	{
		"1xx": ofStatus(1), "2xx": ofStatus(2), "3xx": ofStatus(3), "4xx": ofStatus(4), "5xx": ofStatus(5),
		"error": (*Summary).failed,
	},
}

func ofClass(class string) func(*Summary) bool {
	return func(s *Summary) bool { return classOf(s.Type) == class }
}

func ofStatus(hundreds int) func(*Summary) bool {
	return func(s *Summary) bool { return s.Status/100 == hundreds }
}

// classOf sorts media types into a few classes. Streams belong to none.
func classOf(typ string) string {
	major, minor, _ := strings.Cut(typ, "/")
	switch {
	case typ == "" || minor == "event-stream" || strings.HasPrefix(minor, "grpc"):
		return ""
	case major == "image":
		return "image"
	case major == "audio" || major == "video" || strings.HasSuffix(minor, "mpegurl") || minor == "dash+xml":
		return "media"
	case minor == "json" || strings.HasSuffix(minor, "+json"):
		return "json"
	case minor == "html" || minor == "xhtml+xml":
		return "html"
	case minor == "xml" || strings.HasSuffix(minor, "+xml"):
		return "xml"
	case strings.HasSuffix(minor, "javascript") || strings.HasSuffix(minor, "ecmascript"):
		return "js"
	case major == "text" || minor == "x-www-form-urlencoded":
		return "text"
	}
	return "binary"
}

// only returns the test for a list of kinds.
func only(names string) func(*Summary) bool {
	groups := make([][]func(*Summary) bool, len(kinds))
	for name := range strings.SplitSeq(names, ",") {
		if name == "" {
			continue
		}
		known := false
		for i, group := range kinds {
			if is := group[name]; is != nil {
				groups[i], known = append(groups[i], is), true
			}
		}
		if !known {
			return func(*Summary) bool { return false }
		}
	}
	return func(s *Summary) bool {
		for _, any := range groups {
			if len(any) > 0 && !slices.ContainsFunc(any, func(is func(*Summary) bool) bool { return is(s) }) {
				return false
			}
		}
		return true
	}
}

// hostOf cuts the host, and the port unless it is the usual one, out of a URL.
// It does not parse all of it,
// because it runs over every record.
func hostOf(url string) string {
	scheme, rest, ok := strings.Cut(url, "://")
	if ok {
		url = rest
	}
	if i := strings.IndexAny(url, "/?#"); i >= 0 {
		url = url[:i]
	}
	switch scheme {
	case "https", "wss":
		return strings.TrimSuffix(url, ":443")
	case "http", "ws":
		return strings.TrimSuffix(url, ":80")
	}
	return url
}

// HostCount is how many records went to one host.
type HostCount struct {
	Host  string `json:"host"`
	Count int    `json:"count"`

	// Alone means that some of them came from no known program.
	Alone bool `json:"alone,omitempty"`
	More  bool `json:"more,omitempty"` // there are paths below it, not told for those of a program
}

// AppCount is how many records came from one program, and where they went.
type AppCount struct {
	App   string      `json:"app"`
	Path  string      `json:"path"`
	Count int         `json:"count"`
	Hosts []HostCount `json:"hosts"`
}

// Groups counts requests for the sidebar.
type Groups struct {
	Hosts  []HostCount
	Apps   []AppCount
	Total  int
	Marked int

	// Bytes is the size of the responses that the filter's host and program
	// leave.
	Bytes int64

	// Levels are the parts of the paths that were asked for, by host and path.
	Levels map[string]Level
}

// Groups counts the matching records by program and by host. Each count tells
// what choosing that entry would show, so the host and the program that the
// filter names do not matter. The order is alphabetical, so that the lists do
// not jump around while requests arrive. open names the hosts and paths, such as
// "a.test/v1", whose next level is counted, too.
func (s *Store) Groups(f Filter, open ...string) (g Groups) {
	paths := newTree(open)
	type app struct {
		AppCount
		hosts map[string]*HostCount
	}
	byHost, byApp := map[string]*HostCount{}, map[string]*app{}
	count := func(in map[string]*HostCount, host string) *HostCount {
		h := in[host]
		if h == nil {
			h = &HostCount{Host: host}
			in[host] = h
		}
		h.Count++
		return h
	}
	sorted := func(in map[string]*HostCount) []HostCount {
		out := make([]HostCount, 0, len(in))
		for _, h := range in {
			out = append(out, *h)
		}
		slices.SortFunc(out, func(a, b HostCount) int { return strings.Compare(a.Host, b.Host) })
		return out
	}
	after := f.After
	marked := f.Marked
	f.After, f.Marked = 0, false
	s.each(f, func(sum *Summary, mark bool) {
		if mark {
			g.Marked++
		}
		if marked && !mark || !marked && sum.ID <= after {
			return
		}
		g.Total++
		host := hostOf(sum.URL)
		if f.holds(sum, host) {
			g.Bytes += sum.RespSize
		}
		h, at := count(byHost, host), steps(sum.URL)
		h.More = h.More || at != ""
		paths.add(host, at)
		if sum.App == "" {
			h.Alone = true
			return
		}
		a := byApp[sum.App]
		if a == nil {
			a = &app{AppCount{App: sum.App, Path: sum.appPath}, map[string]*HostCount{}}
			byApp[sum.App] = a
		}
		a.Count++
		count(a.hosts, host)
	})
	g.Hosts, g.Apps = sorted(byHost), make([]AppCount, 0, len(byApp))
	for _, a := range byApp {
		a.Hosts = sorted(a.hosts)
		g.Apps = append(g.Apps, a.AppCount)
	}
	slices.SortFunc(g.Apps, func(a, b AppCount) int {
		return cmp.Or(strings.Compare(strings.ToLower(a.App), strings.ToLower(b.App)), strings.Compare(a.App, b.App))
	})
	g.Levels = paths.levels()
	return g
}

// each visits the records that match everything but the filter's host and
// program, oldest first. It reports whether the content of some of them still
// has to be searched; those are left out until then.
func (s *Store) each(f Filter, visit func(sum *Summary, marked bool)) (searching bool) {
	ss := s.all()
	after := min(max(f.After, 0), int64(len(ss)))
	if f.Marked {
		after = 0
	}
	m := s.matcher(f.Terms, after)
	defer func() { searching = m.close() }()
	kind := only(f.Only)
	for _, sl := range ss[after:] {
		mark := sl.marked.Load()
		if f.Marked && !mark {
			continue
		}
		st := sl.state.Load()
		sum := &st.sum
		if st.tx != nil {
			v := st.tx.summary()
			sum = &v
		} else if st.gone {
			continue
		}
		if kind(sum) && m.match(sum, mark) {
			visit(sum, mark)
		}
	}
	return false
}

// chosen visits all that match.
func (s *Store) chosen(f Filter, visit func(sum *Summary, marked bool)) bool {
	return s.each(f, func(sum *Summary, mark bool) {
		if f.holds(sum, hostOf(sum.URL)) {
			visit(sum, mark)
		}
	})
}

func (s *Store) all() []*slot {
	s.recMu.Lock()
	defer s.recMu.Unlock()
	return s.slots[:len(s.slots):len(s.slots)] // elements are never replaced
}

// List returns one page of the matching records and how many match in total.
// limit 0 only counts.
func (s *Store) List(f Filter, offset, limit int) (page []Summary, total int) {
	p := s.Page(f, offset, limit, 0)
	return p.Records, p.Total
}

// Page is a part of a list.
type Page struct {
	Records []Summary `json:"records"`
	Total   int       `json:"total"`
	// Searching tells that more may turn up, because the content of some
	// records is still being searched.
	Searching bool `json:"searching"`
	// Index is where the record that was asked for stands in the whole list,
	// or -1.
	Index int `json:"index"`
}

// Page returns records from offset on, and finds the place of one record.
func (s *Store) Page(f Filter, offset, limit int, find int64) Page {
	p := Page{Records: []Summary{}, Index: -1}
	add := func(sum *Summary, mark bool) {
		if sum.ID == find {
			p.Index = p.Total
		}
		if p.Total >= offset && len(p.Records) < limit {
			p.Records = append(p.Records, *sum)
			p.Records[len(p.Records)-1].Marked = mark
		}
		p.Total++
	}
	compare := order(f.Sort)
	if compare == nil {
		p.Searching = s.chosen(f, add)
		return p
	}
	type entry struct {
		sum  *Summary
		mark bool
	}
	var all []entry
	p.Searching = s.chosen(f, func(sum *Summary, mark bool) { all = append(all, entry{sum, mark}) })
	slices.SortFunc(all, func(a, b entry) int { return cmp.Or(compare(a.sum, b.sum), cmp.Compare(a.sum.ID, b.sum.ID)) })
	for _, e := range all {
		add(e.sum, e.mark)
	}
	return p
}

// order returns nil for the order of arrival.
func order(column string) (compare func(a, b *Summary) int) {
	name, down := strings.CutPrefix(column, "-")
	switch name {
	case "status":
		compare = func(a, b *Summary) int { return cmp.Compare(a.Status, b.Status) }
	case "method":
		compare = func(a, b *Summary) int { return strings.Compare(a.Method, b.Method) }
	case "url":
		compare = func(a, b *Summary) int { return strings.Compare(a.URL, b.URL) }
	case "app":
		compare = func(a, b *Summary) int { return strings.Compare(a.App, b.App) }
	case "server":
		compare = func(a, b *Summary) int { return strings.Compare(a.Server, b.Server) }
	case "type":
		compare = func(a, b *Summary) int { return strings.Compare(a.Type, b.Type) }
	case "size":
		compare = func(a, b *Summary) int { return cmp.Compare(a.RespSize, b.RespSize) }
	case "time":
		compare = func(a, b *Summary) int { return cmp.Compare(a.Duration, b.Duration) }
	case "id":
		compare = func(a, b *Summary) int { return cmp.Compare(a.ID, b.ID) }
	default:
		return nil
	}
	if down {
		up := compare
		return func(a, b *Summary) int { return up(b, a) }
	}
	return compare
}

// Find returns the first record after the given ID that came from a client
// address, or 0.
func (s *Store) Find(after int64, client string) int64 {
	ss := s.all()
	for i := after; i < int64(len(ss)); i++ {
		st := ss[i].state.Load()
		if st.tx == nil {
			if r, _, err := s.Get(i + 1); err == nil && r.Client == client {
				return i + 1
			}
		} else if st.tx.r.Client == client { // never changes
			return i + 1
		}
	}
	return 0
}

// Match returns the IDs of the matching records, oldest first. It waits until
// the content of all of them has been searched.
func (s *Store) Match(ctx context.Context, f Filter) ([]int64, error) {
	for {
		var ids []int64
		if !s.chosen(f, func(sum *Summary, _ bool) { ids = append(ids, sum.ID) }) {
			return ids, nil
		}
		select {
		case <-ctx.Done():
			return nil, ctx.Err()
		case <-time.After(20 * time.Millisecond):
		}
	}
}

// Count returns the highest record ID so far.
func (s *Store) Count() int64 { return int64(len(s.all())) }

// Version changes whenever any record does.
func (s *Store) Version() int64 { return s.version.Load() }

// Touch announces a change to something that is shown along with the records.
func (s *Store) Touch() { s.version.Add(1) }

// ErrNoRecord reports an unknown ID.
var ErrNoRecord = errors.New("no such record")

// Get returns a record. While the transaction runs, it is what is known so
// far. done tells the two apart: the body is stored then, and errors in it are
// known.
func (s *Store) Get(id int64) (r Record, done bool, err error) {
	ss := s.all()
	if id < 1 || id > int64(len(ss)) {
		return r, false, ErrNoRecord
	}
	st := ss[id-1].state.Load()
	if st.tx != nil {
		st.tx.mu.Lock()
		done = st.tx.whole
		st.tx.mu.Unlock()
		return st.tx.snapshot(), done, nil
	}
	if st.gone {
		return r, true, ErrNoRecord
	}
	f, err := os.Open(filepath.Join(s.Dir, "index.jsonl"))
	if err != nil {
		return r, true, err
	}
	defer f.Close()
	b := make([]byte, st.n)
	if _, err := f.ReadAt(b, st.off); err != nil {
		return r, true, err
	}
	return r, true, json.Unmarshal(b, &r)
}

// Encoding names what was done to a body before it was sent, or returns "".
func (b *Body) Encoding(header string) string {
	enc := strings.ToLower(HeaderValue(header, "Content-Encoding"))
	if enc == "identity" || b.Stored == 0 || b.Plain {
		return ""
	}
	return enc
}

// Open returns a reader over the stored part of a body.
func (b *Body) Open(dir string) io.ReadCloser { return &bodyReader{dir: dir, ext: b.Extents} }

type bodyReader struct {
	dir string
	ext []Extent
	f   *os.File
	seg int
	pos int64 // within ext[0]
}

func (r *bodyReader) Read(p []byte) (int, error) {
	for len(r.ext) > 0 && r.pos >= int64(r.ext[0].Len) {
		r.ext, r.pos = r.ext[1:], 0
	}
	if len(r.ext) == 0 {
		return 0, io.EOF
	}
	e := r.ext[0]
	if r.f == nil || r.seg != e.Seg {
		r.Close()
		f, err := os.Open(segPath(r.dir, e.Seg))
		if err != nil {
			return 0, err
		}
		r.f, r.seg = f, e.Seg
	}
	n, err := r.f.ReadAt(p[:min(int64(len(p)), int64(e.Len)-r.pos)], e.Off+r.pos)
	r.pos += int64(n)
	if n > 0 {
		err = nil
	}
	return n, err
}

func (r *bodyReader) Close() error {
	if r.f == nil {
		return nil
	}
	err := r.f.Close()
	r.f = nil
	return err
}
