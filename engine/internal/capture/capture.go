// Package capture stores traffic without ever slowing it down. Bodies go to
// append-only segment files; finished transactions go to an index.
//
// The index is a file of JSON lines, with a summary of each in memory.
package capture

import (
	"bufio"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"sync"
	"sync/atomic"
	"time"

	"midhop/internal/proc"
)

// Limits bounds what is kept.
type Limits struct {
	Queue   int64 // bytes waiting for the disk, across all connections
	Body    int64 // bytes kept per body
	Segment int64 // bytes per segment file
	Total   int64 // bytes of segments kept
}

// DefaultLimits are the v0.1 defaults.
var DefaultLimits = Limits{Queue: 32 << 20, Body: 10 << 20, Segment: 64 << 20, Total: 2 << 30}

// Extent locates one stored piece of a body.
type Extent struct {
	Seg int   `json:"s"`
	Off int64 `json:"o"`
	Len int   `json:"n"`
	At  int64 `json:"t"` // microseconds after the transaction started
}

// Body is one direction's payload.
type Body struct {
	Size      int64    `json:"size"` // bytes that passed through
	Stored    int64    `json:"stored"`
	Truncated string   `json:"truncated,omitempty"` // "limit" or "queue", or "import" if a file did not hold it
	Plain     bool     `json:"plain,omitempty"`     // stored without the encoding that the header names
	Extents   []Extent `json:"extents,omitempty"`
}

// Frame describes one WebSocket frame.
type Frame struct {
	At     int64 `json:"t"`
	Client bool  `json:"client"`
	Fin    bool  `json:"fin"`
	RSV    byte  `json:"rsv,omitempty"`
	Op     byte  `json:"op"`
	Len    int64 `json:"len"`
}

// Record is one finished transaction.
type Record struct {
	ID         int64     `json:"id"`
	Start      time.Time `json:"start"`
	Kind       string    `json:"kind"` // http, websocket, tunnel, event
	Client     string    `json:"client,omitempty"`
	App        string    `json:"app,omitempty"` // the program that asked, if it runs on this machine
	AppPath    string    `json:"app_path,omitempty"`
	PID        int       `json:"pid,omitempty"`
	Method     string    `json:"method,omitempty"`
	URL        string    `json:"url"`
	Op         string    `json:"op,omitempty"` // what a GraphQL or JSON-RPC request asks for
	Proto      string    `json:"proto,omitempty"`
	Server     string    `json:"server,omitempty"` // the address that was connected to, unless Via has it
	Via        string    `json:"via,omitempty"`    // the upstream proxy, which alone knows the server
	Link       *Link     `json:"link,omitempty"`
	Setup      *Setup    `json:"setup,omitempty"`
	Reused     bool      `json:"reused,omitempty"` // it went out on a connection that was used before
	Status     int       `json:"status,omitempty"`
	ReqHeader  string    `json:"req_header,omitempty"`
	RespHeader string    `json:"resp_header,omitempty"`
	RespTrail  string    `json:"resp_trailer,omitempty"`
	FirstByte  int64     `json:"first_byte_us,omitempty"`
	Duration   int64     `json:"duration_us"`
	Error      string    `json:"error,omitempty"`
	Fault      *Fault    `json:"fault,omitempty"` // of a GraphQL or JSON-RPC request
	Call       *Call     `json:"call,omitempty"`  // of gRPC-Web or Connect, if only the body tells how it ended
	Req        Body      `json:"req"`
	Resp       Body      `json:"resp"`
	Rules      []string  `json:"rules,omitempty"`   // names of the rules that changed it
	SentTo     string    `json:"sent_to,omitempty"` // the address a rule put in place of URL
	Note       string    `json:"note,omitempty"`    // why a rule could not do its work
	Log        string    `json:"log,omitempty"`     // what scripts wrote to the console
	Held       string    `json:"held,omitempty"`    // "request" or "response" while it waits at a breakpoint
	Frames     []Frame   `json:"frames,omitempty"`
	FramesLost int64     `json:"frames_lost,omitempty"`
}

type item struct {
	tx   *Tx
	resp bool
	at   int64
	data []byte
	done bool
}

// Store owns one session directory.
type Store struct {
	Dir    string
	lim    Limits
	ch     chan item
	queued atomic.Int64
	closed chan struct{}
	mu     sync.RWMutex
	shut   bool
	ending sync.WaitGroup // ended transactions not yet queued

	seg     *os.File
	segNo   int
	segOff  int64
	sizes   map[int]int64
	total   int64
	index   *os.File
	diskErr error
	// Delay slows the writer down; tests use it to simulate a stuck disk.
	Delay time.Duration

	recMu   sync.Mutex
	slots   []*slot // slot i belongs to record i+1
	version atomic.Int64
	idxOff  int64
	kept    bool

	paused   atomic.Bool
	markMu   sync.Mutex // held while the marks are written
	searchMu sync.Mutex
	searches map[needle]*search
}

// Open creates a session directory under root.
func Open(root string, lim Limits) (*Store, error) {
	dir := filepath.Join(root, time.Now().Format("20060102-150405.000000"))
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return nil, err
	}
	idx, err := os.OpenFile(filepath.Join(dir, "index.jsonl"), os.O_CREATE|os.O_EXCL|os.O_WRONLY|os.O_APPEND, 0o600)
	if err != nil {
		return nil, err
	}
	s := &Store{Dir: dir, lim: lim, ch: make(chan item, 4096), closed: make(chan struct{}), index: idx, sizes: map[int]int64{}}
	if err := s.rotate(); err != nil {
		idx.Close()
		return nil, err
	}
	go s.loop()
	return s, nil
}

// Reopen continues a session that an earlier engine left behind. Requests
// that were still running then are lost.
func Reopen(dir string, lim Limits) (*Store, error) {
	idx, err := os.OpenFile(filepath.Join(dir, "index.jsonl"), os.O_RDWR|os.O_APPEND, 0o600)
	if err != nil {
		return nil, err
	}
	s := &Store{Dir: dir, lim: lim, ch: make(chan item, 4096), closed: make(chan struct{}), index: idx, sizes: map[int]int64{}}
	s.kept = readOwner(dir).Kept
	if err := s.reload(idx); err != nil {
		idx.Close()
		return nil, err
	}
	if err := s.rotate(); err != nil {
		idx.Close()
		return nil, err
	}
	go s.loop()
	return s, nil
}

func (s *Store) reload(idx *os.File) error {
	if err := s.readIndex(idx); err != nil && !errors.Is(err, errDamaged) {
		return err
	}
	// A crash can leave a partial last line, which the next one would join.
	// Windows cuts no file by a handle that can only append.
	if err := os.Truncate(idx.Name(), s.idxOff); err != nil {
		return err
	}
	s.loadMarks()
	es, err := os.ReadDir(s.Dir)
	if err != nil {
		return err
	}
	for _, e := range es {
		var n int
		if _, err := fmt.Sscanf(e.Name(), "segment-%d.blob", &n); err != nil {
			continue
		}
		fi, err := e.Info()
		if err != nil {
			return err
		}
		s.sizes[n], s.segNo = fi.Size(), max(s.segNo, n)
		s.total += fi.Size()
	}
	return nil
}

// Close flushes everything queued, including every transaction that has ended.
func (s *Store) Close() error {
	s.mu.Lock()
	if s.shut {
		s.mu.Unlock()
		<-s.closed
		return s.diskErr
	}
	s.shut = true
	s.mu.Unlock()
	s.ending.Wait() // the writer is still draining the queue
	close(s.ch)
	<-s.closed
	return s.diskErr
}

// Tx collects one transaction.
type Tx struct {
	s     *Store
	mu    sync.Mutex
	r     Record
	ended bool
	whole bool // all of it is stored, and the writer has looked for errors
	from  *proc.Origin
	acct  [2]struct {
		sent int64
		cut  string
	}
	// written by the writer goroutine, under mu
	ext    [2][]Extent
	stored [2]int64
	// for the writer alone, see learn
	head   []byte
	tries  int
	learnt bool
	starts *starts
}

// Pause lets requests pass unrecorded, or ends that. Those already in the
// list are recorded to their end.
func (s *Store) Pause(on bool) { s.paused.Store(on) }

// Paused reports whether new requests are left out.
func (s *Store) Paused() bool { return s.paused.Load() }

// Begin starts a transaction. While the recording is paused, nothing is kept
// of it.
func (s *Store) Begin(kind, client, method, url string) *Tx {
	if s.Paused() {
		return &Tx{s: s, r: Record{Start: time.Now()}, ended: true}
	}
	return s.Record(kind, client, method, url)
}

// Record is Begin, even while the recording is paused.
func (s *Store) Record(kind, client, method, url string) *Tx {
	t := &Tx{s: s, r: Record{Start: time.Now(), Kind: kind, Client: client, Method: method, URL: url}}
	sl := new(slot)
	sl.state.Store(&state{tx: t})
	s.recMu.Lock()
	s.slots = append(s.slots, sl)
	t.r.ID = int64(len(s.slots))
	s.recMu.Unlock()
	s.version.Add(1)
	return t
}

// From names the program behind the transaction, perhaps before it is known.
func (t *Tx) From(o *proc.Origin) *Tx {
	if o == nil {
		return t
	}
	t.mu.Lock()
	ended := t.ended
	if !ended {
		t.from = o
	}
	t.mu.Unlock()
	if ended {
		return t
	}
	select {
	case <-o.Done():
	default:
		go func() { <-o.Done(); t.s.version.Add(1) }()
	}
	return t
}

// fill copies the program into a record; mu is held.
func (t *Tx) fill(r *Record) {
	if t.from == nil {
		return
	}
	if a := t.from.App(); a != nil {
		r.App, r.AppPath, r.PID = a.Name, a.Path, a.PID
	}
}

// Edit changes the record under its lock.
func (t *Tx) Edit(f func(*Record)) {
	t.mu.Lock()
	defer t.mu.Unlock()
	if !t.ended {
		f(&t.r)
		t.s.version.Add(1)
	}
}

// Since returns microseconds since the transaction started.
// ID returns the number of the record, or 0 if there is none.
func (t *Tx) ID() int64 { return t.r.ID }

func (t *Tx) Since() int64 { return time.Since(t.r.Start).Microseconds() }

type sink struct {
	t    *Tx
	resp bool
}

// ReqBody and RespBody are writers that never block and never fail.
func (t *Tx) ReqBody() io.Writer  { return sink{t, false} }
func (t *Tx) RespBody() io.Writer { return sink{t, true} }

func side(resp bool) int {
	if resp {
		return 1
	}
	return 0
}

func (k sink) Write(p []byte) (int, error) {
	n, t, s := len(p), k.t, k.t.s
	if n == 0 {
		return 0, nil
	}
	t.mu.Lock()
	defer t.mu.Unlock()
	if t.ended {
		return n, nil
	}
	b := &t.r.Req
	if k.resp {
		b = &t.r.Resp
	}
	b.Size += int64(n)
	s.version.Add(1)
	a := &t.acct[side(k.resp)]
	if a.cut != "" {
		return n, nil
	}
	if room := s.lim.Body - a.sent; int64(len(p)) > room {
		a.cut = "limit"
		if p = p[:max(room, 0)]; len(p) == 0 {
			return n, nil
		}
	}
	if s.queued.Add(int64(len(p))) > s.lim.Queue {
		s.queued.Add(-int64(len(p)))
		a.cut = "queue"
		return n, nil
	}
	it := item{tx: t, resp: k.resp, at: t.Since(), data: append([]byte(nil), p...)}
	if !s.offer(it) {
		s.queued.Add(-int64(len(p)))
		a.cut = "queue"
		return n, nil
	}
	a.sent += int64(len(p))
	return n, nil
}

// offer queues a piece of a body, or reports that there is no room.
func (s *Store) offer(it item) bool {
	s.mu.RLock()
	defer s.mu.RUnlock()
	if s.shut {
		return false
	}
	select {
	case s.ch <- it:
		return true
	default:
		return false
	}
}

// finish queues the end of a transaction. It may have to wait for room, so it
// does that in the background; Close waits for it.
func (s *Store) finish(t *Tx) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	if s.shut {
		return
	}
	s.ending.Go(func() { s.ch <- item{tx: t, done: true} })
}

const maxFrames = 20000

// AddFrame notes a WebSocket frame.
func (t *Tx) AddFrame(f Frame) {
	t.Edit(func(r *Record) {
		if len(r.Frames) >= maxFrames {
			r.FramesLost++
			return
		}
		f.At = t.Since()
		r.Frames = append(r.Frames, f)
	})
}

// End finishes the transaction. Later calls do nothing.
func (t *Tx) End(err error) {
	t.mu.Lock()
	if t.ended {
		t.mu.Unlock()
		return
	}
	t.ended = true
	t.r.Duration = t.Since()
	if err != nil {
		t.r.Error = err.Error()
	}
	t.r.Req.Truncated, t.r.Resp.Truncated = t.acct[0].cut, t.acct[1].cut
	t.mu.Unlock()
	t.s.version.Add(1)
	t.s.finish(t)
}

func (s *Store) loop() {
	defer close(s.closed)
	idx := bufio.NewWriter(s.index)
	var written []indexed // encoded, but perhaps still in the buffer
	flush := func() {
		if err := idx.Flush(); err != nil {
			s.note(err)
			return // the records stay readable from memory
		}
		for _, w := range written {
			w.slot.state.Store(w.state)
		}
		if len(written) > 0 && s.searching() {
			s.version.Add(1) // their content can be searched now
		}
		written = written[:0]
	}
	for it := range s.ch {
		if s.Delay > 0 {
			time.Sleep(s.Delay)
		}
		if !it.done {
			s.write(it)
			if !it.resp {
				it.tx.learn(it.data)
			} else {
				it.tx.follow(nil)
			}
			s.queued.Add(-int64(len(it.data)))
			if len(s.ch) == 0 && len(written) > 0 {
				flush() // the records that ended before this piece
			}
			continue
		}
		it.tx.settle()
		it.tx.conclude()
		it.tx.inspect()
		it.tx.complete()
		r := it.tx.snapshot()
		line, err := json.Marshal(r)
		if err == nil {
			_, err = idx.Write(append(line, '\n'))
		}
		if s.note(err); err == nil {
			s.recMu.Lock()
			sl := s.slots[r.ID-1]
			s.recMu.Unlock()
			written = append(written, indexed{sl, &state{sum: r.summary(true).pack(), off: s.idxOff, n: len(line)}})
			s.idxOff += int64(len(line)) + 1
		}
		if len(s.ch) == 0 || len(written) >= 256 {
			flush()
		}
	}
	flush()
	s.note(s.index.Close())
	s.note(s.seg.Close())
}

// complete lets those know who wait for the record.
func (t *Tx) complete() {
	t.mu.Lock()
	t.whole = true
	t.mu.Unlock()
	t.s.version.Add(1)
}

// settle gives the search for the program a moment to end. Only the writer
// waits here, never the traffic.
func (t *Tx) settle() {
	if t.from == nil {
		return
	}
	select {
	case <-t.from.Done():
	case <-time.After(100 * time.Millisecond):
	}
}

func (s *Store) note(err error) {
	if err != nil && s.diskErr == nil {
		s.diskErr = err
		fmt.Fprintln(os.Stderr, "midhop: capture storage failed:", err)
	}
}

func (s *Store) write(it item) {
	if s.segOff+int64(len(it.data)) > s.lim.Segment && s.segOff > 0 {
		if err := s.rotate(); err != nil {
			s.note(err)
			return
		}
	}
	n, err := s.seg.Write(it.data)
	off := s.segOff
	s.segOff += int64(n)
	s.sizes[s.segNo] += int64(n)
	s.total += int64(n)
	if err != nil {
		s.note(err)
		return
	}
	it.tx.mu.Lock()
	defer it.tx.mu.Unlock()
	i := side(it.resp)
	ext := it.tx.ext[i]
	it.tx.stored[i] += int64(n)
	// Adjacent pieces merge unless they arrived over 1 ms apart, so the timing
	// of server-sent events survives.
	if k := len(ext) - 1; k >= 0 && ext[k].Seg == s.segNo && ext[k].Off+int64(ext[k].Len) == off && it.at-ext[k].At < 1000 {
		ext[k].Len += n
		return
	}
	it.tx.ext[i] = append(ext, Extent{Seg: s.segNo, Off: off, Len: n, At: it.at})
}

func (s *Store) rotate() error {
	f, err := os.OpenFile(s.segPath(s.segNo+1), os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0o600)
	if err != nil {
		return err
	}
	if s.seg != nil {
		s.note(s.seg.Close())
	}
	s.seg, s.segOff = f, 0
	s.segNo++
	for old := 1; s.total > s.lim.Total-s.lim.Segment && old < s.segNo; old++ {
		sz, ok := s.sizes[old]
		if !ok {
			continue
		}
		// Windows keeps a file that another program reads. The next one goes
		// instead, and this one is tried again later.
		if err := os.Remove(s.segPath(old)); err != nil && !errors.Is(err, fs.ErrNotExist) {
			continue
		}
		s.total -= sz
		delete(s.sizes, old)
	}
	return nil
}

func (s *Store) segPath(n int) string { return segPath(s.Dir, n) }

func segPath(dir string, n int) string {
	return filepath.Join(dir, fmt.Sprintf("segment-%04d.blob", n))
}

// Read returns every record of a session.
func Read(dir string) ([]Record, error) {
	f, err := os.Open(filepath.Join(dir, "index.jsonl"))
	if err != nil {
		return nil, err
	}
	defer f.Close()
	var out []Record
	dec := json.NewDecoder(f)
	for {
		var r Record
		err := dec.Decode(&r)
		// A crash can leave a partial last line; keep what came before it.
		if errors.Is(err, io.EOF) || errors.Is(err, io.ErrUnexpectedEOF) {
			return out, nil
		}
		if err != nil {
			return out, err
		}
		out = append(out, r)
	}
}

// Copy writes a stored body to w.
func (b *Body) Copy(dir string, w io.Writer) error {
	for _, e := range b.Extents {
		f, err := os.Open(segPath(dir, e.Seg))
		if err != nil {
			return err
		}
		_, err = io.Copy(w, io.NewSectionReader(f, e.Off, int64(e.Len)))
		f.Close()
		if err != nil {
			return err
		}
	}
	return nil
}

// Latest returns the newest session directory under root.
func Latest(root string) (string, error) {
	es, err := os.ReadDir(root)
	if err != nil {
		return "", err
	}
	for i := len(es) - 1; i >= 0; i-- {
		if es[i].IsDir() {
			return filepath.Join(root, es[i].Name()), nil
		}
	}
	return "", errors.New("no captured session")
}
