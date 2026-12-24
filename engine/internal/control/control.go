// Package control serves the UI over local IPC. It never shares a port with
// the proxy, so captured programs cannot reach it.
package control

import (
	"bufio"
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"net/http"
	"path/filepath"
	"strconv"
	"time"

	"tapira/internal/capture"
	"tapira/internal/content"
	"tapira/internal/engine"
	"tapira/internal/rules"
)

// Protocol is raised when a change would confuse an older UI.
const Protocol = 22

// Path returns the socket file.
func Path(dir string) string { return filepath.Join(dir, "control.sock") }

// Status describes the engine.
type Status struct {
	Protocol    int    `json:"protocol"`
	ID          string `json:"id"`
	Managed     bool   `json:"managed"` // started by the UI, which also stops it
	Addr        string `json:"addr"`
	Shared      string `json:"shared"`        // where other devices reach it, or ""
	Upstream    string `json:"upstream"`      // "direct" or a URL without its password
	Down        bool   `json:"upstream_down"` // the upstream itself does not answer
	SystemProxy string `json:"system_proxy"`  // "off", "on" or "lost" to another program
	Restored    int    `json:"restored"`      // requests taken over from a crashed engine
	Paused      bool   `json:"paused"`        // requests pass without being recorded
	Held        int64  `json:"held"`          // changes whenever the messages at breakpoints do
}

// Engine is what the UI can see and do.
type Engine struct {
	Store          *capture.Store
	Status         func() Status
	SetSystemProxy func(on bool) error
	Share          func(ip string) error  // listens for other devices, too; "" ends that
	Devices        func() []engine.Device // that came in since then
	Trusted        func() bool            // whether HTTPS can be read without errors in other programs
	Trust          func() error           // asks the user to trust the certificate
	// Shutdown ends the engine. keep leaves the session to the next one as it
	// is. Otherwise the settings decide, and the user has cleared the list up
	// to the record after.
	Shutdown    func(keep bool, after int64)
	Rules       *rules.Set
	Replay      func(engine.Replay) (int64, error)
	Sockets     Sockets
	Settings    func() Settings
	SetSettings func(Settings) error
	Direct      func() // leaves out an upstream that is down, until the next change
	Certificate func() Certificate
	Untrust     func() error
	Holds       Holds
}

// Holds are the messages that wait at a breakpoint.
type Holds interface {
	Attend() (leave func())
	HeldVersion() int64
	Held() ([]engine.Held, int64)
	HeldBody(id int64) ([]byte, error)
	Release(id int64, r engine.Release) error
}

// Sockets are the WebSockets that the user opened from here.
type Sockets interface {
	Writable(id int64) bool
	SendMessage(id int64, text string) error
	CloseSocket(id int64) error
}

// Settings are kept between runs.
type Settings struct {
	Upstream    string   `json:"upstream"`    // "auto", "direct" or a URL
	Passthrough []string `json:"passthrough"` // hosts that are not decrypted

	ClientCerts []engine.ClientCert `json:"client_certs"` // for servers that ask who the client is
	Reverse     []engine.Reverse    `json:"reverse"`      // ports that stand for a server
	KeepSession bool                `json:"keep_session"` // when the user quits the app
}

// Certificate describes the root that signs for every captured host.
type Certificate struct {
	Path        string    `json:"path"`
	Fingerprint string    `json:"fingerprint"` // SHA-256
	Expires     time.Time `json:"expires"`
	Trusted     bool      `json:"trusted"`
}

const (
	maxPage  = 500
	interval = 100 * time.Millisecond // between change notices
)

// Handler returns the API.
func (e *Engine) Handler() http.Handler {
	m := http.NewServeMux()
	m.HandleFunc("GET /status", func(w http.ResponseWriter, r *http.Request) { send(w, e.status()) })
	m.HandleFunc("GET /records", e.records)
	m.HandleFunc("GET /records/{id}", e.record)
	m.HandleFunc("GET /groups", e.groups)
	m.HandleFunc("GET /stats", e.stats)
	m.HandleFunc("GET /records/{id}/request", func(w http.ResponseWriter, r *http.Request) { e.body(w, r, false) })
	m.HandleFunc("GET /records/{id}/response", func(w http.ResponseWriter, r *http.Request) { e.body(w, r, true) })
	m.HandleFunc("GET /records/{id}/messages", e.messages)
	m.HandleFunc("POST /records/{id}/messages", func(w http.ResponseWriter, r *http.Request) {
		var in struct {
			Text string `json:"text"`
		}
		if read(w, r, &in) {
			e.socket(w, r, func(id int64) error { return e.Sockets.SendMessage(id, in.Text) })
		}
	})
	m.HandleFunc("POST /records/{id}/close", func(w http.ResponseWriter, r *http.Request) {
		e.socket(w, r, e.Sockets.CloseSocket)
	})
	m.HandleFunc("GET /har", e.har)
	m.HandleFunc("POST /har", e.importHAR)
	m.HandleFunc("PUT /marks", e.marks)
	m.HandleFunc("PUT /recording", e.recording)
	m.HandleFunc("GET /held", func(w http.ResponseWriter, r *http.Request) {
		list, version := e.Holds.Held()
		send(w, map[string]any{"held": list, "version": version})
	})
	m.HandleFunc("GET /held/{id}/body", func(w http.ResponseWriter, r *http.Request) {
		id, _ := strconv.ParseInt(r.PathValue("id"), 10, 64)
		b, err := e.Holds.HeldBody(id)
		if err != nil {
			fail(w, http.StatusNotFound, err)
			return
		}
		w.Header().Set("Content-Type", "application/octet-stream")
		_, _ = w.Write(b)
	})
	m.HandleFunc("PUT /held/{id}", e.release)
	m.HandleFunc("GET /rules", func(w http.ResponseWriter, r *http.Request) { e.sendRules(w) })
	m.HandleFunc("PUT /rules", e.putRules)
	m.HandleFunc("POST /replay", e.replay)
	m.HandleFunc("GET /settings", func(w http.ResponseWriter, r *http.Request) { send(w, e.Settings()) })
	m.HandleFunc("PUT /settings", e.putSettings)
	m.HandleFunc("POST /upstream/direct", func(w http.ResponseWriter, r *http.Request) {
		e.Direct()
		send(w, e.status())
	})
	m.HandleFunc("GET /certificate", func(w http.ResponseWriter, r *http.Request) { send(w, e.Certificate()) })
	m.HandleFunc("DELETE /certificate/trust", func(w http.ResponseWriter, r *http.Request) {
		if err := e.Untrust(); err != nil {
			fail(w, http.StatusConflict, err)
			return
		}
		send(w, e.Certificate())
	})
	m.HandleFunc("GET /events", e.events)
	m.HandleFunc("PUT /system-proxy", e.systemProxy)
	m.HandleFunc("GET /devices", func(w http.ResponseWriter, r *http.Request) {
		send(w, map[string]any{"devices": e.Devices()})
	})
	m.HandleFunc("PUT /shared", func(w http.ResponseWriter, r *http.Request) {
		var in struct {
			IP string `json:"ip"`
		}
		if !read(w, r, &in) {
			return
		}
		if err := e.Share(in.IP); err != nil {
			fail(w, http.StatusConflict, err)
			return
		}
		send(w, e.status())
	})
	m.HandleFunc("POST /certificate/trust", func(w http.ResponseWriter, r *http.Request) {
		if err := e.Trust(); err != nil {
			fail(w, http.StatusConflict, err)
			return
		}
		send(w, map[string]bool{"trusted": e.Trusted()})
	})
	m.HandleFunc("POST /shutdown", func(w http.ResponseWriter, r *http.Request) {
		after, err := number(r, "after", 0)
		if err != nil {
			fail(w, http.StatusBadRequest, err)
			return
		}
		// The whole answer goes out first, because this ends the server.
		w.Header().Set("Content-Length", "0")
		w.WriteHeader(http.StatusAccepted)
		_ = http.NewResponseController(w).Flush()
		e.Shutdown(r.URL.Query().Get("keep") == "1", after)
	})
	return m
}

// read decodes a request into v.
func read(w http.ResponseWriter, r *http.Request, v any) bool {
	d := json.NewDecoder(http.MaxBytesReader(w, r.Body, 32<<20))
	if err := d.Decode(v); err != nil {
		fail(w, http.StatusBadRequest, err)
		return false
	}
	return true
}

func (e *Engine) sendRules(w http.ResponseWriter) {
	list := e.Rules.All()
	if list == nil {
		list = []rules.Rule{}
	}
	send(w, map[string]any{"rules": list})
}

func (e *Engine) putRules(w http.ResponseWriter, r *http.Request) {
	var in struct {
		Rules []rules.Rule `json:"rules"`
	}
	if !read(w, r, &in) {
		return
	}
	if err := e.Rules.Replace(in.Rules); err != nil {
		fail(w, http.StatusBadRequest, err)
		return
	}
	e.sendRules(w)
}

// marks sets or takes away the mark of some records.
func (e *Engine) marks(w http.ResponseWriter, r *http.Request) {
	var in struct {
		IDs []int64 `json:"ids"`
		On  bool    `json:"on"`
	}
	if !read(w, r, &in) {
		return
	}
	if err := e.Store.SetMarks(in.IDs, in.On); err != nil {
		fail(w, http.StatusInternalServerError, err)
		return
	}
	send(w, map[string]bool{"on": in.On})
}

func (e *Engine) recording(w http.ResponseWriter, r *http.Request) {
	var in struct {
		On *bool `json:"on"`
	}
	if !read(w, r, &in) {
		return
	}
	if in.On == nil {
		fail(w, http.StatusBadRequest, errors.New(`send {"on": true} or {"on": false}`))
		return
	}
	e.Store.Pause(!*in.On)
	send(w, e.status())
}

// release lets a held message go on.
func (e *Engine) release(w http.ResponseWriter, r *http.Request) {
	id, _ := strconv.ParseInt(r.PathValue("id"), 10, 64)
	var in engine.Release
	if !read(w, r, &in) {
		return
	}
	switch err := e.Holds.Release(id, in); {
	case errors.Is(err, engine.ErrNotHeld):
		fail(w, http.StatusNotFound, err)
	case err != nil:
		fail(w, http.StatusBadRequest, err)
	default:
		send(w, map[string]bool{"released": true})
	}
}

func (e *Engine) replay(w http.ResponseWriter, r *http.Request) {
	var in engine.Replay
	if !read(w, r, &in) {
		return
	}
	id, err := e.Replay(in)
	if err != nil {
		fail(w, http.StatusBadRequest, err)
		return
	}
	send(w, map[string]int64{"id": id})
}

func (e *Engine) socket(w http.ResponseWriter, r *http.Request, do func(id int64) error) {
	id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
	if err == nil {
		err = do(id)
	}
	if err != nil {
		fail(w, http.StatusConflict, err)
		return
	}
	send(w, map[string]bool{"done": true})
}

func (e *Engine) putSettings(w http.ResponseWriter, r *http.Request) {
	in := e.Settings() // fields left out keep their value
	if !read(w, r, &in) {
		return
	}
	if err := e.SetSettings(in); err != nil {
		fail(w, http.StatusConflict, err)
		return
	}
	send(w, e.Settings())
}

func (e *Engine) status() Status {
	s := e.Status()
	s.Protocol, s.Paused = Protocol, e.Store.Paused()
	if e.Holds != nil {
		s.Held = e.Holds.HeldVersion()
	}
	return s
}

func send(w http.ResponseWriter, v any) {
	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(v)
}

func fail(w http.ResponseWriter, code int, err error) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	_ = json.NewEncoder(w).Encode(map[string]string{"error": err.Error()})
}

// number reads a query parameter that must not be negative.
func number(r *http.Request, name string, def int64) (int64, error) {
	v := r.URL.Query().Get(name)
	if v == "" {
		return def, nil
	}
	n, err := strconv.ParseInt(v, 10, 64)
	if err != nil || n < 0 {
		return 0, fmt.Errorf("bad %s %q", name, v)
	}
	return n, nil
}

func (e *Engine) records(w http.ResponseWriter, r *http.Request) {
	after, err1 := number(r, "after", 0)
	offset, err2 := number(r, "offset", 0)
	limit, err3 := number(r, "limit", 100)
	find, err4 := number(r, "find", 0)
	if err := errors.Join(err1, err2, err3, err4); err != nil {
		fail(w, http.StatusBadRequest, err)
		return
	}
	f, err := filter(r, after)
	if err != nil {
		fail(w, http.StatusBadRequest, err)
		return
	}
	send(w, e.Store.Page(f, int(offset), int(min(limit, maxPage)), find))
}

// filter reads the conditions of the list. The ones of the form are in
// "where", as a JSON array.
func filter(r *http.Request, after int64) (f capture.Filter, err error) {
	q := r.URL.Query()
	var where []capture.Condition
	if s := q.Get("where"); s != "" {
		if err := json.Unmarshal([]byte(s), &where); err != nil {
			return f, err
		}
	}
	terms, err := capture.Compile(where)
	if err != nil {
		return f, err
	}
	return capture.Filter{
		After: after, Terms: terms, Only: q.Get("only"), Host: q.Get("host"), Path: q.Get("path"), App: q.Get("app"),
		Marked: q.Get("marked") == "1", Sort: q.Get("sort"),
	}, nil
}

func (e *Engine) groups(w http.ResponseWriter, r *http.Request) {
	after, err := number(r, "after", 0)
	if err != nil {
		fail(w, http.StatusBadRequest, err)
		return
	}
	f, err := filter(r, after)
	if err != nil {
		fail(w, http.StatusBadRequest, err)
		return
	}
	var open []string
	if s := r.URL.Query().Get("open"); s != "" {
		if err := json.Unmarshal([]byte(s), &open); err != nil {
			fail(w, http.StatusBadRequest, err)
			return
		}
	}
	g := e.Store.Groups(f, open...)
	out := map[string]any{"total": g.Total, "marked": g.Marked, "hosts": g.Hosts, "apps": g.Apps, "bytes": g.Bytes}
	if len(open) > 0 {
		out["levels"] = g.Levels
	}
	send(w, out)
}

func (e *Engine) find(w http.ResponseWriter, r *http.Request) (rec capture.Record, done, ok bool) {
	id, _ := strconv.ParseInt(r.PathValue("id"), 10, 64)
	rec, done, err := e.Store.Get(id)
	if errors.Is(err, capture.ErrNoRecord) {
		fail(w, http.StatusNotFound, err)
	} else if err != nil {
		fail(w, http.StatusInternalServerError, err)
	}
	return rec, done, err == nil
}

func (e *Engine) record(w http.ResponseWriter, r *http.Request) {
	rec, done, ok := e.find(w, r)
	if !ok {
		return
	}
	// The pieces and frames can be many; /messages has them in a useful form.
	rec.Req.Extents, rec.Resp.Extents, rec.Frames = nil, nil, nil
	send(w, struct {
		capture.Record
		Done     bool `json:"done"`
		Writable bool `json:"writable,omitempty"` // a WebSocket that takes messages from here
	}{rec, done, !done && rec.Kind == "websocket" && e.Sockets != nil && e.Sockets.Writable(rec.ID)})
}

// body sends stored bytes. With decode=1 it undoes the content encodings the
// standard library knows; X-Encoding names the one that is left, if any.
func (e *Engine) body(w http.ResponseWriter, r *http.Request, resp bool) {
	offset, err1 := number(r, "offset", 0)
	limit, err2 := number(r, "limit", 1<<62)
	if err := errors.Join(err1, err2); err != nil {
		fail(w, http.StatusBadRequest, err)
		return
	}
	rec, _, ok := e.find(w, r)
	if !ok {
		return
	}
	b, header := &rec.Req, rec.ReqHeader
	if resp {
		b, header = &rec.Resp, rec.RespHeader
	}
	raw := b.Open(e.Store.Dir)
	defer raw.Close()
	src, enc := io.Reader(raw), b.Encoding(header)
	if r.URL.Query().Get("decode") == "1" && enc != "" {
		if d := content.Decoder(enc, raw); d != nil {
			src, enc = d, ""
		} else {
			// Whatever the attempt consumed must be sent as well.
			again := b.Open(e.Store.Dir)
			defer again.Close()
			src = again
		}
	}
	// The first read tells a missing segment from an empty body.
	br := bufio.NewReader(src)
	if _, err := br.Peek(1); errors.Is(err, fs.ErrNotExist) {
		fail(w, http.StatusGone, errors.New("this body was removed to stay within the storage limit"))
		return
	}
	w.Header().Set("Content-Type", "application/octet-stream")
	if enc != "" {
		w.Header().Set("X-Encoding", enc)
	}
	if _, err := io.CopyN(io.Discard, br, offset); err != nil {
		return
	}
	// A cut or still growing body ends early; what was decoded is still good.
	_, _ = io.Copy(w, io.LimitReader(br, limit))
}

// decoded reads up to limit bytes of a body and names the encoding that is
// left, if any.
func (e *Engine) decoded(b *capture.Body, header string, limit int64) ([]byte, string, error) {
	data, err := e.load(b)
	if err != nil {
		return nil, "", err
	}
	enc := b.Encoding(header)
	if enc == "" {
		return data, "", nil
	}
	d := content.Decoder(enc, bytes.NewReader(data))
	if d == nil {
		return data, enc, nil
	}
	data, _ = io.ReadAll(io.LimitReader(d, limit)) // a cut body still has its start
	return data, "", nil
}

// events tells the UI that something changed, at most ten times a second. It
// carries no records, so a slow reader costs nothing and misses nothing.
func (e *Engine) events(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "text/event-stream")
	if e.Holds != nil {
		defer e.Holds.Attend()() // someone is there to release what waits
	}
	rc := http.NewResponseController(w)
	t := time.NewTicker(interval)
	defer t.Stop()
	version, last, idle := int64(-1), Status{}, 0
	for {
		v, st := e.Store.Version(), e.status()
		if v != version || st != last {
			b, _ := json.Marshal(map[string]any{"count": e.Store.Count(), "version": v, "status": st})
			if _, err := fmt.Fprintf(w, "data: %s\n\n", b); err != nil {
				return
			}
			version, last, idle = v, st, 0
		} else if idle++; idle >= 100 { // notices a UI that went away
			if _, err := io.WriteString(w, ":\n\n"); err != nil {
				return
			}
			idle = 0
		}
		if rc.Flush() != nil {
			return
		}
		select {
		case <-r.Context().Done():
			return
		case <-t.C:
		}
	}
}

// systemProxy refuses to break every HTTPS connection of the system by
// accident: without a trusted certificate it needs "untrusted": true.
func (e *Engine) systemProxy(w http.ResponseWriter, r *http.Request) {
	var in struct {
		On        *bool `json:"on"`
		Untrusted bool  `json:"untrusted"`
	}
	if err := json.NewDecoder(io.LimitReader(r.Body, 1024)).Decode(&in); err != nil || in.On == nil {
		fail(w, http.StatusBadRequest, errors.New(`send {"on": true} or {"on": false}`))
		return
	}
	if *in.On && !in.Untrusted && !e.Trusted() {
		fail(w, http.StatusPreconditionFailed, errors.New("the certificate is not trusted yet"))
		return
	}
	if err := e.SetSystemProxy(*in.On); err != nil {
		fail(w, http.StatusConflict, err)
		return
	}
	send(w, e.status())
}
