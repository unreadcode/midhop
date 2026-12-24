package engine

import (
	"bytes"
	"compress/gzip"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"slices"
	"strings"
	"sync"
	"time"

	"midhop/internal/capture"
	"midhop/internal/rules"
	"midhop/internal/script"
)

// Rules for bodies and breakpoints need a message as a whole, so only those
// that such a rule names are read into memory, and only up to this size.
const maxWhole = 8 << 20

// Every held message keeps its body in memory.
const maxHeld = 100

// message is a request or a response that can be changed as a whole.
type message struct {
	response bool
	asked    string // the header that a response answers
	method   string
	url      string
	status   int
	header   string // the fields that may be edited, one per line
	body     []byte
	bodyless bool // for example the answer to HEAD
}

var (
	errAborted = errors.New("stopped at a breakpoint")
	errLeft    = errors.New("the client left while the message was held")
)

// framing fields are set anew when a message changes, or belong to the
// connection. They are neither shown for editing nor taken from there.
var framing = map[string]bool{
	"Connection": true, "Content-Length": true, "Expect": true, "Keep-Alive": true, "Proxy-Authorization": true,
	"Proxy-Connection": true, "Te": true, "Trailer": true, "Transfer-Encoding": true, "Upgrade": true,
}

// eachField calls f with every field of a header, together with its folded
// lines. It leaves out the pseudo fields of HTTP/2.
func eachField(text string, f func(name, line string)) {
	name, field := "", ""
	flush := func() {
		if field != "" {
			f(http.CanonicalHeaderKey(name), field)
		}
		field = ""
	}
	for line := range strings.Lines(text) {
		line = strings.TrimRight(line, "\r\n") + "\r\n"
		if line[0] == ' ' || line[0] == '\t' {
			if field != "" {
				field += line
			}
			continue
		}
		flush()
		if n, _, ok := strings.Cut(line, ":"); ok && n != "" {
			name, field = strings.TrimSpace(n), line
		}
	}
	flush()
}

func fieldOf(text, name string) (value string) {
	eachField(text, func(n, line string) {
		if n == name && value == "" {
			_, v, _ := strings.Cut(line, ":")
			value = strings.TrimSpace(v)
		}
	})
	return value
}

// editable returns the fields that a user may change.
func editable(text string) string {
	var b strings.Builder
	eachField(text, func(n, line string) {
		if !framing[n] {
			b.WriteString(line)
		}
	})
	return b.String()
}

func dropField(text, name string) string {
	var b strings.Builder
	eachField(text, func(n, line string) {
		if n != name {
			b.WriteString(line)
		}
	})
	return b.String()
}

func fields(text string) http.Header {
	h := http.Header{}
	eachField(text, func(n, line string) {
		_, v, _ := strings.Cut(line, ":")
		h.Add(n, strings.TrimSpace(strings.ReplaceAll(v, "\r\n", "")))
	})
	return h
}

// wants returns the encodings to ask for if the answer is going to be changed.
func wants(edits []*rules.Rule, accept string, hit rules.Hit) []*rules.Rule {
	if len(hit.RespBody) == 0 && hit.HoldResp == nil {
		return edits
	}
	edits = slices.Clone(edits)
	if accept != "" {
		value := "identity"
		if strings.Contains(strings.ToLower(accept), "gzip") {
			value = "gzip"
		}
		edits = append(edits, &rules.Rule{Op: "set", Field: "Accept-Encoding", Value: value})
	}
	if len(hit.RespBody) > 0 { // "not modified" has nothing to change
		edits = append(edits, &rules.Rule{Op: "remove", Field: "If-Modified-Since"}, &rules.Rule{Op: "remove", Field: "If-None-Match"})
	}
	return edits
}

// take reads a body into memory and undoes gzip. If that is not possible, why
// tells the reason. In every case raw is the body as it came.
func take(header string, length int64, body io.Reader) (data []byte, raw io.Reader, why string, err error) {
	media, _, _ := strings.Cut(strings.ToLower(fieldOf(header, "Content-Type")), ";")
	media = strings.TrimSpace(media)
	switch {
	case media == "text/event-stream" || strings.HasPrefix(media, "application/grpc"):
		return nil, body, "it is a stream", nil
	case length > maxWhole:
		return nil, body, "it is larger than 8 MB", nil
	}
	all, err := io.ReadAll(io.LimitReader(body, maxWhole+1))
	if err != nil {
		return nil, nil, "", err
	}
	if len(all) > maxWhole {
		return nil, io.MultiReader(bytes.NewReader(all), body), "it is larger than 8 MB", nil
	}
	raw = bytes.NewReader(all)
	switch enc := strings.ToLower(fieldOf(header, "Content-Encoding")); enc {
	case "", "identity":
		return all, raw, "", nil
	case "gzip", "x-gzip":
		if len(all) == 0 {
			return all, raw, "", nil
		}
		z, err := gzip.NewReader(bytes.NewReader(all))
		if err == nil {
			data, err = io.ReadAll(io.LimitReader(z, maxWhole+1))
		}
		if err != nil {
			return nil, raw, "its compression is damaged", nil
		}
		if len(data) > maxWhole {
			return nil, raw, "it is larger than 8 MB", nil
		}
		return data, raw, "", nil
	default:
		return nil, raw, "it is compressed with " + enc, nil
	}
}

// swap lets a body be read from elsewhere, and still closed.
func swap(body io.ReadCloser, from io.Reader) io.ReadCloser {
	if from == io.Reader(body) {
		return body
	}
	return struct {
		io.Reader
		io.Closer
	}{from, body}
}

// revise applies rules for bodies and lets the user change the message. If it
// returns false, the message goes on as it was, with raw for its body.
func (e *Engine) revise(tx *capture.Tx, m *message, length int64, body io.Reader, edits []*rules.Rule, stop *rules.Rule, gone func() <-chan struct{}) (raw io.Reader, changed bool, err error) {
	header := m.header
	var data []byte
	var why string
	if raw = body; !m.bodyless {
		if data, raw, why, err = take(header, length, body); err != nil {
			return nil, false, err
		}
	}
	if why != "" {
		tx.Edit(func(r *capture.Record) { r.Note = "content not changed or held: " + why })
		return raw, false, nil
	}
	m.header, m.body = editable(header), data
	var used []string
	for _, r := range edits {
		if r.Program() != nil {
			changed, err := e.script(tx, r, m)
			if err != nil {
				tx.Edit(func(rec *capture.Record) { rec.Note = r.Title() + ": " + err.Error() })
			} else if changed {
				used = append(used, r.Title())
			}
		} else if !m.bodyless {
			out, err := r.Rewrite(m.body, maxWhole)
			if err != nil {
				tx.Edit(func(rec *capture.Record) { rec.Note = r.Title() + ": " + err.Error() })
				continue
			}
			if !bytes.Equal(out, m.body) {
				m.body, used = out, append(used, r.Title())
			}
		}
	}
	if stop != nil {
		stage := "request"
		if m.response {
			stage = "response"
		}
		tx.Edit(func(r *capture.Record) { r.Held = stage })
		edited, err := e.hold(m, tx.ID(), gone())
		tx.Edit(func(r *capture.Record) { r.Held = "" })
		if err != nil {
			return nil, false, err
		}
		if edited {
			used = append(used, stop.Title())
		}
	}
	if len(used) == 0 {
		return raw, false, nil
	}
	if !m.bodyless {
		m.header = dropField(m.header, "Content-Encoding")
	}
	tx.Edit(func(r *capture.Record) {
		r.Rules = slices.Clone(r.Rules)
		for _, name := range used { // the same rule may have changed the request
			if !slices.Contains(r.Rules, name) {
				r.Rules = append(r.Rules, name)
			}
		}
	})
	return bytes.NewReader(m.body), true, nil
}

// script lets a rule's program change the message. If it fails, the message
// stays as it is.
func (e *Engine) script(tx *capture.Tx, r *rules.Rule, m *message) (changed bool, err error) {
	request := script.Message{Method: m.method, URL: m.url, Header: m.header, Body: m.body}
	var response *script.Message
	if m.response {
		request = script.Message{Method: m.method, URL: m.url, Header: editable(m.asked)}
		response = &script.Message{Status: m.status, Header: m.header, Body: m.body}
	}
	out, log, err := r.Program().Run(request, response, maxWhole)
	if log != "" {
		tx.Edit(func(rec *capture.Record) { rec.Log += log })
	}
	if err != nil {
		return false, err
	}
	if m.response {
		out.Method, out.URL = m.method, m.url
	}
	if out.Method == m.method && out.URL == m.url && out.Status == m.status && out.Header == m.header && bytes.Equal(out.Body, m.body) {
		return false, nil
	}
	body := string(out.Body)
	rel := Release{Method: out.Method, URL: out.URL, Status: out.Status, Header: out.Header, Body: &body}
	if out.Method == m.method && out.URL == m.url && out.Status == m.status {
		// What the client sent need not be valid as long as nobody touches it.
		rel.Header = editable(out.Header)
		if err := checkHeader(rel.Header); err != nil {
			return false, err
		}
	} else if err := rel.check(m.response, m.method); err != nil {
		return false, err
	}
	m.apply(rel)
	return true, nil
}

// rebuild makes a header block for HTTP/1 out of a changed message. old is
// the block that it had.
func (m *message) rebuild(start string, old []byte) []byte {
	var b strings.Builder
	b.WriteString(start + "\r\n" + m.header)
	size := m.response || len(m.body) > 0
	_, rest, _ := strings.Cut(string(old), "\n")
	eachField(rest, func(n, line string) {
		switch n {
		case "Connection", "Keep-Alive", "Upgrade":
			b.WriteString(line)
		case "Content-Length":
			if m.bodyless && m.status != http.StatusNoContent {
				b.WriteString(line) // describes what GET would return
			} else {
				size = true
			}
		}
	})
	if size && !m.bodyless {
		fmt.Fprintf(&b, "Content-Length: %d\r\n", len(m.body))
	}
	b.WriteString("\r\n")
	return []byte(b.String())
}

// Held is a message that waits for the user.
type Held struct {
	ID       int64     `json:"id"`
	Record   int64     `json:"record"` // 0 if it is not recorded
	Since    time.Time `json:"since"`
	Response bool      `json:"response"`
	Method   string    `json:"method"`
	URL      string    `json:"url"`
	Status   int       `json:"status,omitempty"`
	Header   string    `json:"header"`
	Size     int       `json:"size"`
	Bodyless bool      `json:"bodyless,omitempty"` // it can have no body
}

// Release tells what becomes of a held message.
type Release struct {
	Abort bool `json:"abort"`
	Edit  bool `json:"edit"` // use what follows; otherwise the message goes on as it is

	Method string  `json:"method"` // of a request
	URL    string  `json:"url"`    // of a request
	Status int     `json:"status"` // of a response
	Header string  `json:"header"`
	Body   *string `json:"body"` // nil keeps the body
}

type held struct {
	Held
	m      *message
	answer chan Release
}

// holds are the messages that wait. They wait only while a user interface is
// there to release them.
type holds struct {
	mu      sync.Mutex
	users   int
	last    int64
	version int64
	list    []*held // oldest first
}

// Attend tells that a user interface is there, until leave is called. When
// the last one leaves, everything that waits goes on.
func (e *Engine) Attend() (leave func()) {
	h := &e.holds
	h.mu.Lock()
	defer h.mu.Unlock()
	h.users++
	return sync.OnceFunc(func() {
		h.mu.Lock()
		defer h.mu.Unlock()
		if h.users--; h.users == 0 && len(h.list) > 0 {
			for _, w := range h.list {
				w.answer <- Release{}
			}
			h.list = nil
			h.version++
		}
	})
}

// match finds the rules for a request. Without a user interface nothing can be
// held, so nothing is read ahead for it either.
func (e *Engine) match(method, url string) rules.Hit {
	hit := e.Rules.Match(method, url)
	if hit.HoldReq != nil || hit.HoldResp != nil {
		e.holds.mu.Lock()
		defer e.holds.mu.Unlock()
		if e.holds.users == 0 {
			hit.HoldReq, hit.HoldResp = nil, nil
		}
	}
	return hit
}

// sameServer reports whether two addresses differ in their path at most.
func sameServer(a, b string) bool {
	x, err1 := url.Parse(a)
	y, err2 := url.Parse(b)
	return err1 == nil && err2 == nil && x.Scheme == y.Scheme && strings.EqualFold(x.Host, y.Host)
}

// Held returns the messages that wait, and a number that changes with them.
func (e *Engine) Held() ([]Held, int64) {
	h := &e.holds
	h.mu.Lock()
	defer h.mu.Unlock()
	out := make([]Held, len(h.list))
	for i, w := range h.list {
		out[i] = w.Held
	}
	return out, h.version
}

// HeldVersion returns only the number.
func (e *Engine) HeldVersion() int64 {
	e.holds.mu.Lock()
	defer e.holds.mu.Unlock()
	return e.holds.version
}

// ErrNotHeld means that a message does not wait any more.
var ErrNotHeld = errors.New("this message is not held any more")

// HeldBody returns the body of a message that waits.
func (e *Engine) HeldBody(id int64) ([]byte, error) {
	h := &e.holds
	h.mu.Lock()
	defer h.mu.Unlock()
	for _, w := range h.list {
		if w.ID == id {
			return w.m.body, nil // not changed as long as it is in the list
		}
	}
	return nil, ErrNotHeld
}

// Release lets a message go on, unless what the user made of it is not valid.
func (e *Engine) Release(id int64, r Release) error {
	h := &e.holds
	h.mu.Lock()
	defer h.mu.Unlock()
	for i, w := range h.list {
		if w.ID != id {
			continue
		}
		if !r.Abort && r.Edit {
			if err := r.check(w.Response, w.Method); err != nil {
				return err
			}
		}
		w.answer <- r
		h.list = slices.Delete(h.list, i, i+1)
		h.version++
		return nil
	}
	return ErrNotHeld
}

func checkHeader(text string) error {
	for line := range strings.Lines(text) {
		line = strings.TrimRight(line, "\r\n")
		if line == "" || line[0] == ' ' || line[0] == '\t' {
			continue
		}
		name, value, ok := strings.Cut(line, ":")
		if !ok || !rules.ValidField(strings.TrimSpace(name), value) {
			return fmt.Errorf("%q is not a header", line)
		}
	}
	return nil
}

// check makes sure that a request with this method, or its response, can
// become what r says.
func (r *Release) check(response bool, method string) error {
	if err := checkHeader(r.Header); err != nil {
		return err
	}
	r.Header = editable(r.Header)
	if response {
		if r.Status < 200 || r.Status > 599 {
			return fmt.Errorf("%d is not a status that a response can have", r.Status)
		}
		return nil
	}
	r.Method = strings.ToUpper(strings.TrimSpace(r.Method))
	if !rules.ValidField(r.Method, "") {
		return fmt.Errorf("%q is not a method", r.Method)
	}
	if r.Method != method && (r.Method == http.MethodHead || method == http.MethodHead || r.Method == http.MethodConnect) {
		return fmt.Errorf("%s cannot become %s, the client would not understand the answer", method, r.Method)
	}
	r.URL = strings.TrimSpace(r.URL)
	u, err := url.Parse(r.URL)
	if err != nil {
		return err
	}
	if u.Scheme != "http" && u.Scheme != "https" || u.Hostname() == "" {
		return errors.New("the address must start with http:// or https://")
	}
	r.URL = u.String()
	return nil
}

// hold waits until the user releases the message, and changes it accordingly.
func (e *Engine) hold(m *message, record int64, gone <-chan struct{}) (edited bool, err error) {
	h := &e.holds
	h.mu.Lock()
	if h.users == 0 || len(h.list) >= maxHeld {
		h.mu.Unlock()
		return false, nil
	}
	h.last++
	h.version++
	w := &held{Held{h.last, record, time.Now(), m.response, m.method, m.url, m.status, m.header, len(m.body), m.bodyless}, m, make(chan Release, 1)}
	h.list = append(h.list, w)
	h.mu.Unlock()
	leave := func(err error) (bool, error) {
		h.mu.Lock()
		defer h.mu.Unlock()
		if i := slices.Index(h.list, w); i >= 0 {
			h.list = slices.Delete(h.list, i, i+1)
			h.version++
		}
		return false, err
	}
	select {
	case r := <-w.answer:
		if r.Abort {
			return false, errAborted
		}
		if !r.Edit {
			return false, nil
		}
		m.apply(r)
		return true, nil
	case <-gone:
		return leave(errLeft)
	case <-e.quit:
		return leave(http.ErrServerClosed)
	}
}

// apply takes over what a checked Release says.
func (m *message) apply(r Release) {
	m.header = r.Header
	if m.response {
		m.status = r.Status
		m.bodyless = m.method == http.MethodHead || noContent(m.status)
	} else {
		m.method, m.url = r.Method, r.URL
	}
	if m.bodyless {
		m.body = nil
	} else if r.Body != nil {
		m.body = []byte(*r.Body)
	}
}

// moveHost lets the Host field follow a changed address, unless the user gave
// it another value.
func (m *message) moveHost(before string) {
	old, err1 := url.Parse(before)
	now, err2 := url.Parse(m.url)
	if err1 != nil || err2 != nil || old.Host == now.Host || !strings.EqualFold(fieldOf(m.header, "Host"), old.Host) {
		return
	}
	m.header = "Host: " + now.Host + "\r\n" + dropField(m.header, "Host")
}
