package capture

import (
	"encoding/json"
	"fmt"
	"io"
	"regexp"
	"strconv"
	"strings"

	"midhop/internal/content"
)

// GraphQL and JSON-RPC answer with 200 even if they could not do what was
// asked, and only the body tells. The writer looks at it once the answer has
// passed.

const (
	faultLimit = 4 << 20 // how much of an answer is read, without its compression
	maxFaults  = 5
	faultText  = 500
)

// Fault is what an answer says that went wrong, although HTTP calls it a
// success.
type Fault struct {
	Kind    string       `json:"kind"`              // "GraphQL" or "JSON-RPC"
	Partial bool         `json:"partial,omitempty"` // there is something of what was asked for, too
	Count   int          `json:"count"`             // of the errors, of which the first are here
	Errors  []FaultError `json:"errors"`
}

// FaultError is one of them.
type FaultError struct {
	Message string `json:"message"`
	Path    string `json:"path,omitempty"` // the field that it is about, such as "user.posts[0].title"
	Code    string `json:"code,omitempty"`
}

// inspect looks for errors in the answer to a known operation, and for the end
// of a call. Only the writer calls it, when all of the body is stored.
func (t *Tx) inspect() {
	t.mu.Lock()
	r := t.r
	r.Resp.Extents, r.Resp.Stored = t.ext[1], t.stored[1]
	t.mu.Unlock()
	if r.Kind != "http" || len(r.Resp.Extents) == 0 {
		return
	}
	stored := r.Resp.Open(t.s.Dir)
	defer stored.Close()
	if r.Op == "" {
		if r.Resp.Truncated != "" || r.Resp.Stored != r.Resp.Size {
			return // the end is missing
		}
		if c := r.callIn(stored); c != nil {
			t.mu.Lock()
			t.r.Call = c
			t.mu.Unlock()
			t.s.version.Add(1)
		}
		return
	}
	body := r.unpacked(stored)
	if body == nil {
		return
	}
	f := faultIn(io.LimitReader(body, faultLimit))
	if f == nil {
		return
	}
	t.mu.Lock()
	t.r.Fault = f
	t.mu.Unlock()
	t.s.version.Add(1)
}

// unpacked undoes the compression of a stored answer, or returns nil if it
// cannot.
func (r *Record) unpacked(stored io.Reader) io.Reader {
	enc := strings.ToLower(HeaderValue(r.RespHeader, "Content-Encoding"))
	if enc == "" || enc == "identity" || r.Resp.Plain {
		return stored
	}
	return content.Decoder(enc, stored)
}

// brief cuts a text that is too long for the list.
func brief(s string) string { return clip(s, faultText) }

// answer is one object in the body of an answer.
type answer struct {
	rpc, some bool // some of what was asked for is there
	fault     Fault
}

// faultIn reads one answer or a list of them, as far as it goes.
func faultIn(body io.Reader) *Fault {
	d := json.NewDecoder(body)
	d.UseNumber()
	first, err := d.Token()
	if err != nil {
		return nil
	}
	var all Fault
	some := false
	add := func(a answer) {
		some = some || a.some
		if a.fault.Count == 0 {
			return
		}
		all.Kind = a.fault.Kind
		all.Count += a.fault.Count
		all.Errors = append(all.Errors, a.fault.Errors[:min(len(a.fault.Errors), maxFaults-len(all.Errors))]...)
	}
	switch first {
	case json.Delim('{'):
		add(readAnswer(d))
	case json.Delim('['):
		for {
			if next, err := d.Token(); err != nil || next != json.Delim('{') {
				break
			}
			add(readAnswer(d))
		}
	}
	if all.Count == 0 {
		return nil
	}
	all.Partial = some
	return &all
}

func (f *Fault) add(kind string, e FaultError) {
	f.Kind = kind
	if f.Count++; len(f.Errors) < maxFaults {
		e.Message = brief(e.Message)
		f.Errors = append(f.Errors, e)
	}
}

// readAnswer reads an object whose bracket has been read.
func readAnswer(d *json.Decoder) (a answer) {
	var rpc *FaultError
	defer func() {
		if a.rpc && rpc != nil { // the version may come after the error
			a.fault = Fault{}
			a.fault.add("JSON-RPC", *rpc)
		}
	}()
	for {
		key, err := d.Token()
		if err != nil || key == json.Delim('}') {
			return a
		}
		if key == "error" {
			var raw json.RawMessage
			if d.Decode(&raw) != nil {
				return a
			}
			rpc = rpcError(raw)
			continue
		}
		value, err := d.Token()
		if err != nil {
			return a
		}
		switch {
		case key == "jsonrpc":
			a.rpc = true
		case key == "result" && value != nil:
			a.some = true
		case key == "errors" && value == json.Delim('['):
			for d.More() {
				var raw json.RawMessage
				if d.Decode(&raw) != nil {
					return a
				}
				if a.fault.Count >= maxFaults {
					a.fault.Count++ // a short answer can hold a million of them
					continue
				}
				a.fault.add("GraphQL", graphQLError(raw))
			}
		case key == "data" && value == json.Delim('{'):
			// Fields that failed are null.
			for d.More() {
				if _, err := d.Token(); err != nil {
					return a
				}
				field, err := d.Token()
				if err != nil {
					return a
				}
				a.some = a.some || field != nil
				if !skipRest(d, field) {
					return a
				}
			}
		}
		if !skipRest(d, value) {
			return a
		}
	}
}

// skipRest reads to the end of a value whose first token has been read.
func skipRest(d *json.Decoder, first json.Token) bool {
	if first != json.Delim('{') && first != json.Delim('[') {
		return true
	}
	for depth := 1; depth > 0; {
		next, err := d.Token()
		if err != nil {
			return false
		}
		switch next {
		case json.Delim('{'), json.Delim('['):
			depth++
		case json.Delim('}'), json.Delim(']'):
			depth--
		}
	}
	return true
}

// Servers do not always keep to the types, so each part is read by itself.
func parts(raw json.RawMessage) (m map[string]json.RawMessage) {
	_ = json.Unmarshal(raw, &m)
	return m
}

// plain returns a string without its quotes, and any other value as it is.
func plain(raw json.RawMessage) string {
	var s string
	if json.Unmarshal(raw, &s) == nil {
		return s // also for null
	}
	return string(raw)
}

func rpcError(raw json.RawMessage) *FaultError {
	if string(raw) == "null" {
		return nil
	}
	m := parts(raw)
	if m == nil {
		return &FaultError{Message: plain(raw)}
	}
	return &FaultError{Message: plain(m["message"]), Code: plain(m["code"])}
}

func graphQLError(raw json.RawMessage) FaultError {
	m := parts(raw)
	if m == nil {
		return FaultError{Message: plain(raw)}
	}
	e := FaultError{Message: plain(m["message"]), Code: plain(parts(m["extensions"])["code"])}
	var path []any
	_ = json.Unmarshal(m["path"], &path)
	var b strings.Builder
	for _, step := range path {
		switch step := step.(type) {
		case float64:
			fmt.Fprintf(&b, "[%d]", int64(step))
		case string:
			switch {
			case !graphQLName.MatchString(step):
				b.WriteString("[" + strconv.Quote(step) + "]")
			case b.Len() > 0:
				b.WriteString("." + step)
			default:
				b.WriteString(step)
			}
		}
		if b.Len() > faultText {
			break
		}
	}
	e.Path = b.String()
	return e
}

var graphQLName = regexp.MustCompile(`^[A-Za-z_][0-9A-Za-z_]*$`)
