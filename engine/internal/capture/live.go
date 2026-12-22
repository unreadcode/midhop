package capture

import (
	"cmp"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync/atomic"
	"unique"
)

// Summary is what a list shows about one record.
type Summary struct {
	ID        int64  `json:"id"`
	Start     int64  `json:"start_ms"` // Unix time
	Kind      string `json:"kind"`
	Method    string `json:"method,omitempty"`
	URL       string `json:"url"`
	Proto     string `json:"proto,omitempty"`
	Status    int    `json:"status,omitempty"`
	Type      string `json:"type,omitempty"` // media type of the response
	ReqSize   int64  `json:"req_size"`
	RespSize  int64  `json:"resp_size"`
	FirstByte int64  `json:"first_byte_us,omitempty"`
	Duration  int64  `json:"duration_us"`
	Done      bool   `json:"done"`
	Error     string `json:"error,omitempty"`
	App       string `json:"app,omitempty"`
	appPath   string
}

// slot follows one record from memory to disk. Its state is replaced as a
// whole, so readers never hold up the traffic.
type slot struct{ state atomic.Pointer[state] }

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
	return Summary{
		ID: r.ID, Start: r.Start.UnixMilli(), Kind: r.Kind, Method: r.Method, URL: r.URL, Proto: r.Proto,
		Status: r.Status, Type: strings.ToLower(strings.TrimSpace(typ)), ReqSize: r.Req.Size, RespSize: r.Resp.Size,
		FirstByte: r.FirstByte, Duration: r.Duration, Done: done, Error: r.Error,
		App: r.App, appPath: r.AppPath,
	}
}

// pack makes the summary independent of the record, whose strings may be parts
// of a whole header, and shares what many summaries have in common.
func (s Summary) pack() Summary {
	for _, p := range []*string{&s.Kind, &s.Method, &s.Proto, &s.Type, &s.App, &s.appPath} {
		*p = unique.Make(*p).Value()
	}
	s.URL, s.Error = strings.Clone(s.URL), strings.Clone(s.Error)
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
	After int64    // only records with a higher ID
	Words []string // each must occur in the method, status or URL; lower case
	Only  string   // "json", "stream", "error" or empty
	Host  string   // with the port, as Groups returns it, or empty
	App   string   // the name of a program, or empty
}

func (f Filter) match(s *Summary) bool {
	return (f.Host == "" || hostOf(s.URL) == f.Host) && (f.App == "" || s.App == f.App) && f.matchRest(s)
}

// matchRest looks at everything but the host and the program.
func (f Filter) matchRest(s *Summary) bool {
	switch f.Only {
	case "json":
		if s.Type != "application/json" && !strings.HasSuffix(s.Type, "+json") {
			return false
		}
	case "stream":
		if s.Kind != "websocket" && s.Type != "text/event-stream" && !strings.HasPrefix(s.Type, "application/grpc") {
			return false
		}
	case "error":
		if s.Error == "" && s.Status < 400 {
			return false
		}
	}
	if len(f.Words) == 0 {
		return true
	}
	hay := strings.ToLower(s.Method+" "+s.URL) + " " + statusText(s.Status)
	for _, w := range f.Words {
		if !strings.Contains(hay, w) {
			return false
		}
	}
	return true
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
}

// AppCount is how many records came from one program.
type AppCount struct {
	App   string `json:"app"`
	Path  string `json:"path"`
	Count int    `json:"count"`
}

// Groups counts the matching records by host and by program. Each count tells
// what choosing that entry would show: hosts are counted whatever host the
// filter names, programs whatever program. The order is alphabetical, so that
// the lists do not jump around while requests arrive.
func (s *Store) Groups(f Filter) (hosts []HostCount, apps []AppCount, total int) {
	byHost, byApp := map[string]int{}, map[string]*AppCount{}
	s.each(f.After, func(sum *Summary) {
		if !f.matchRest(sum) {
			return
		}
		total++
		host := hostOf(sum.URL)
		if f.App == "" || sum.App == f.App {
			byHost[host]++
		}
		if sum.App != "" && (f.Host == "" || host == f.Host) {
			a := byApp[sum.App]
			if a == nil {
				a = &AppCount{App: sum.App, Path: sum.appPath}
				byApp[sum.App] = a
			}
			a.Count++
		}
	})
	hosts, apps = make([]HostCount, 0, len(byHost)), make([]AppCount, 0, len(byApp))
	for h, n := range byHost {
		hosts = append(hosts, HostCount{h, n})
	}
	for _, a := range byApp {
		apps = append(apps, *a)
	}
	slices.SortFunc(hosts, func(a, b HostCount) int { return strings.Compare(a.Host, b.Host) })
	slices.SortFunc(apps, func(a, b AppCount) int {
		return cmp.Or(strings.Compare(strings.ToLower(a.App), strings.ToLower(b.App)), strings.Compare(a.App, b.App))
	})
	return hosts, apps, total
}

// each visits the records after the given ID, oldest first.
func (s *Store) each(after int64, visit func(*Summary)) {
	ss := s.all()
	for _, sl := range ss[min(max(after, 0), int64(len(ss))):] {
		st := sl.state.Load()
		if st.tx != nil {
			v := st.tx.summary()
			visit(&v)
		} else if !st.gone {
			visit(&st.sum)
		}
	}
}

func statusText(n int) string {
	b, _ := json.Marshal(n)
	return string(b)
}

func (s *Store) all() []*slot {
	s.recMu.Lock()
	defer s.recMu.Unlock()
	return s.slots[:len(s.slots):len(s.slots)] // elements are never replaced
}

// List returns one page of the matching records, oldest first, and how many
// match in total. limit 0 only counts.
func (s *Store) List(f Filter, offset, limit int) (page []Summary, total int) {
	page = []Summary{}
	s.each(f.After, func(sum *Summary) {
		if !f.match(sum) {
			return
		}
		if total >= offset && len(page) < limit {
			page = append(page, *sum)
		}
		total++
	})
	return page, total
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

// Match returns the IDs of the matching records, oldest first.
func (s *Store) Match(f Filter) (ids []int64) {
	s.each(f.After, func(sum *Summary) {
		if f.match(sum) {
			ids = append(ids, sum.ID)
		}
	})
	return ids
}

// Count returns the highest record ID so far.
func (s *Store) Count() int64 { return int64(len(s.all())) }

// Version changes whenever any record does.
func (s *Store) Version() int64 { return s.version.Load() }

// ErrNoRecord reports an unknown ID.
var ErrNoRecord = errors.New("no such record")

// Get returns a record. While the transaction runs, it is what is known so
// far. done tells the two apart.
func (s *Store) Get(id int64) (r Record, done bool, err error) {
	ss := s.all()
	if id < 1 || id > int64(len(ss)) {
		return r, false, ErrNoRecord
	}
	st := ss[id-1].state.Load()
	if st.tx != nil {
		sum := st.tx.summary()
		return st.tx.snapshot(), sum.Done, nil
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
