// Package control serves the UI over local IPC. It never shares a port with
// the proxy, so captured programs cannot reach it.
package control

import (
	"bufio"
	"compress/flate"
	"compress/gzip"
	"compress/zlib"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"net/http"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"shunt/internal/capture"
)

// Protocol is raised when a change would confuse an older UI.
const Protocol = 4

// Path returns the socket file.
func Path(dir string) string { return filepath.Join(dir, "control.sock") }

// Status describes the engine.
type Status struct {
	Protocol    int    `json:"protocol"`
	ID          string `json:"id"`
	Managed     bool   `json:"managed"` // started by the UI, which also stops it
	Addr        string `json:"addr"`
	Upstream    string `json:"upstream"`     // "direct" or a URL without its password
	SystemProxy string `json:"system_proxy"` // "off", "on" or "lost" to another program
}

// Engine is what the UI can see and do.
type Engine struct {
	Store          *capture.Store
	Status         func() Status
	SetSystemProxy func(on bool) error
	Trusted        func() bool  // whether HTTPS can be read without errors in other programs
	Trust          func() error // asks the user to trust the certificate
	Shutdown       func()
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
	m.HandleFunc("GET /records/{id}/request", func(w http.ResponseWriter, r *http.Request) { e.body(w, r, false) })
	m.HandleFunc("GET /records/{id}/response", func(w http.ResponseWriter, r *http.Request) { e.body(w, r, true) })
	m.HandleFunc("GET /events", e.events)
	m.HandleFunc("PUT /system-proxy", e.systemProxy)
	m.HandleFunc("POST /certificate/trust", func(w http.ResponseWriter, r *http.Request) {
		if err := e.Trust(); err != nil {
			fail(w, http.StatusConflict, err)
			return
		}
		send(w, map[string]bool{"trusted": e.Trusted()})
	})
	m.HandleFunc("POST /shutdown", func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusAccepted)
		e.Shutdown()
	})
	return m
}

func (e *Engine) status() Status {
	s := e.Status()
	s.Protocol = Protocol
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
	if err := errors.Join(err1, err2, err3); err != nil {
		fail(w, http.StatusBadRequest, err)
		return
	}
	page, total := e.Store.List(filter(r, after), int(offset), int(min(limit, maxPage)))
	send(w, map[string]any{"total": total, "records": page})
}

func filter(r *http.Request, after int64) capture.Filter {
	q := r.URL.Query()
	return capture.Filter{
		After: after, Words: strings.Fields(strings.ToLower(q.Get("q"))), Only: q.Get("only"), Host: q.Get("host"), App: q.Get("app"),
	}
}

func (e *Engine) groups(w http.ResponseWriter, r *http.Request) {
	after, err := number(r, "after", 0)
	if err != nil {
		fail(w, http.StatusBadRequest, err)
		return
	}
	hosts, apps, total := e.Store.Groups(filter(r, after))
	send(w, map[string]any{"total": total, "hosts": hosts, "apps": apps})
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
	rec.Req.Extents, rec.Resp.Extents = nil, nil
	send(w, struct {
		capture.Record
		Done bool `json:"done"`
	}{rec, done})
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
	rc := b.Open(e.Store.Dir)
	defer rc.Close()
	src, enc := io.Reader(rc), strings.ToLower(capture.HeaderValue(header, "Content-Encoding"))
	if enc == "identity" || b.Stored == 0 {
		enc = ""
	}
	if r.URL.Query().Get("decode") == "1" && enc != "" {
		if d := decoder(enc, rc); d != nil {
			src, enc = d, ""
		} else {
			// Whatever the attempt consumed must be sent as well.
			rc.Close()
			rc = b.Open(e.Store.Dir)
			src = rc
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

// decoder returns nil if the encoding is unknown or the data does not match.
func decoder(enc string, r io.Reader) io.Reader {
	switch enc {
	case "gzip", "x-gzip":
		if z, err := gzip.NewReader(r); err == nil {
			return z
		}
	case "deflate": // zlib by the standard, raw from some servers
		br := bufio.NewReader(r)
		if h, err := br.Peek(2); err == nil && h[0]&15 == 8 && (int(h[0])<<8|int(h[1]))%31 == 0 {
			if z, err := zlib.NewReader(br); err == nil {
				return z
			}
			return nil
		}
		return flate.NewReader(br)
	}
	return nil
}

// events tells the UI that something changed, at most ten times a second. It
// carries no records, so a slow reader costs nothing and misses nothing.
func (e *Engine) events(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "text/event-stream")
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
