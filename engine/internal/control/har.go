package control

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"math"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"midhop/internal/capture"
	"midhop/internal/content"
)

type harPair struct {
	Name  string `json:"name"`
	Value string `json:"value"`
}

type harMessage struct {
	Method      string     `json:"method,omitempty"`
	URL         string     `json:"url,omitempty"`
	Status      *int       `json:"status,omitempty"`
	StatusText  *string    `json:"statusText,omitempty"`
	HTTPVersion string     `json:"httpVersion"`
	Cookies     []harPair  `json:"cookies"`
	Headers     []harPair  `json:"headers"`
	QueryString *[]harPair `json:"queryString,omitempty"`
	PostData    *harBody   `json:"postData,omitempty"`
	Content     *harBody   `json:"content,omitempty"`
	RedirectURL *string    `json:"redirectURL,omitempty"`
	HeadersSize int        `json:"headersSize"`
	BodySize    int64      `json:"bodySize"`
}

type harBody struct {
	Size     *int64 `json:"size,omitempty"`
	MimeType string `json:"mimeType"`
	Text     string `json:"text"`
	Encoding string `json:"encoding,omitempty"`
	Comment  string `json:"comment,omitempty"`
}

type harEntry struct {
	Started  string     `json:"startedDateTime"`
	Time     float64    `json:"time"`
	Request  harMessage `json:"request"`
	Response harMessage `json:"response"`
	Cache    struct{}   `json:"cache"`
	Timings  struct {
		Blocked float64 `json:"blocked,omitempty"`
		DNS     float64 `json:"dns,omitempty"`
		Connect float64 `json:"connect,omitempty"` // with SSL
		SSL     float64 `json:"ssl,omitempty"`
		Send    float64 `json:"send"`
		Wait    float64 `json:"wait"`
		Receive float64 `json:"receive"`
	} `json:"timings"`
	Setup    *capture.Setup `json:"_setup,omitempty"` // with what came before the request
	Reused   bool           `json:"_reused,omitempty"`
	App      string         `json:"_app,omitempty"`
	Error    string         `json:"_error,omitempty"`
	Messages []harFrame     `json:"_webSocketMessages,omitempty"`
	Resource string         `json:"_resourceType,omitempty"`
}

// harFrame is a WebSocket message as Chrome writes it.
type harFrame struct {
	Type   string  `json:"type"` // "send" or "receive"
	Time   float64 `json:"time"` // Unix time in seconds
	Opcode byte    `json:"opcode"`
	Data   string  `json:"data"` // in base64 unless it is text
}

// har exports the matching requests as an HTTP Archive 1.2, which browsers
// and other tools can open. It holds one request in memory at a time.
func (e *Engine) har(w http.ResponseWriter, r *http.Request) {
	after, err := number(r, "after", 0)
	if err != nil {
		fail(w, http.StatusBadRequest, err)
		return
	}
	ids, err := chosen(r)
	if err != nil {
		fail(w, http.StatusBadRequest, err)
		return
	}
	if ids == nil {
		f, err := filter(r, after)
		if err != nil {
			fail(w, http.StatusBadRequest, err)
			return
		}
		if ids, err = e.Store.Match(r.Context(), f); err != nil {
			return // the client is gone
		}
	}
	w.Header().Set("Content-Type", "application/json")
	_, _ = WriteHAR(w, e.Store, ids, false)
}

// HARReport tells what became of the requests that were to be exported.
type HARReport struct {
	Written int
	Partial int // of those written, the ones whose content was not kept completely
	Lost    int // could not be read
}

// InHAR reports whether an archive can hold records of this kind.
func InHAR(kind string) bool { return kind != "tunnel" && kind != "event" }

// WriteHAR exports records as an HTTP Archive 1.2. With redact, the headers
// that log someone in lose their values. The error is that of w.
func WriteHAR(w io.Writer, s *capture.Store, ids []int64, redact bool) (r HARReport, err error) {
	e := &Engine{Store: s}
	if _, err = io.WriteString(w, `{"log":{"version":"1.2","creator":{"name":"Midhop","version":"0.1"},"entries":[`); err != nil {
		return r, err
	}
	sep := "\n"
	for _, id := range ids {
		rec, _, err := s.Get(id)
		if err != nil || rec.ID != id { // the engine has cleared or renumbered the session
			r.Lost++
			continue
		}
		if !InHAR(rec.Kind) {
			continue
		}
		h := e.harEntry(&rec)
		if redact {
			h.redact()
		}
		b, err := json.Marshal(h)
		if err != nil {
			r.Lost++
			continue
		}
		if _, err := io.WriteString(w, sep); err != nil {
			return r, err
		}
		if _, err := w.Write(b); err != nil {
			return r, err
		}
		sep = ",\n"
		r.Written++
		if p := h.Request.PostData; rec.Req.Truncated != "" || rec.Resp.Truncated != "" || rec.FramesLost > 0 ||
			p != nil && p.Comment != "" || h.Response.Content.Comment != "" {
			r.Partial++
		}
	}
	_, err = io.WriteString(w, "\n]}}\n")
	return r, err
}

// Redacted stands for a value that was taken out.
const Redacted = "[redacted]"

func (h *harEntry) redact() {
	for _, m := range []*harMessage{&h.Request, &h.Response} {
		for i := range m.Cookies {
			m.Cookies[i].Value = Redacted
		}
		secret := false
		for i := range m.Headers {
			f := &m.Headers[i]
			// A line that begins with a space goes on with the field before.
			if !strings.HasPrefix(f.Name, " ") && !strings.HasPrefix(f.Name, "\t") {
				switch strings.ToLower(strings.TrimSpace(f.Name)) {
				case "authorization", "proxy-authorization", "cookie", "set-cookie", "x-api-key":
					secret = true
				default:
					secret = false
				}
			} else if secret {
				f.Name = " " // is a part of the value, too
			}
			if secret {
				f.Value = Redacted
			}
		}
	}
}

// chosen reads the "ids" parameter, which takes the place of a filter.
func chosen(r *http.Request) (ids []int64, err error) {
	list := r.URL.Query().Get("ids")
	if list == "" {
		return nil, nil
	}
	for v := range strings.SplitSeq(list, ",") {
		id, err := strconv.ParseInt(v, 10, 64)
		if err != nil {
			return nil, fmt.Errorf("bad ids %q", list)
		}
		ids = append(ids, id)
	}
	return ids, nil
}

func (e *Engine) harEntry(rec *capture.Record) (h harEntry) {
	h.Started = rec.Start.Format(time.RFC3339Nano)
	h.Time = float64(rec.Duration) / 1000
	wait := rec.FirstByte
	if wait == 0 {
		wait = rec.Duration
	}
	h.Setup, h.Reused = rec.Setup, rec.Reused
	// A step counts at least a microsecond, even if the clock did not move.
	const steps = 4
	if s := rec.Setup; s != nil && s.At >= 0 && s.At+s.Total() <= wait+steps {
		t := &h.Timings
		t.Blocked, t.DNS, t.SSL = float64(s.At)/1000, float64(s.DNS)/1000, float64(s.TLS)/1000
		t.Connect = float64(s.Connect+s.Tunnel+s.TLS) / 1000
		h.Timings.Wait = float64(max(wait-s.At-s.Total(), 0)) / 1000
	} else {
		h.Timings.Wait = float64(wait) / 1000
	}
	h.Timings.Receive = float64(rec.Duration-wait) / 1000
	h.App, h.Error = rec.App, rec.Error

	query, empty, text := []harPair{}, "", http.StatusText(rec.Status)
	if u, err := url.Parse(rec.URL); err == nil {
		for _, part := range strings.Split(u.RawQuery, "&") {
			if part == "" {
				continue
			}
			k, v, _ := strings.Cut(part, "=")
			query = append(query, harPair{unescape(k), unescape(v)})
		}
	}
	h.Request = harMessage{Method: rec.Method, URL: rec.URL, HTTPVersion: rec.Proto, Cookies: []harPair{},
		Headers: harHeaders(rec.ReqHeader), QueryString: &query, HeadersSize: -1, BodySize: rec.Req.Size}
	if rec.Req.Size > 0 {
		h.Request.PostData = e.harBody(&rec.Req, rec.ReqHeader)
		h.Request.PostData.Size = nil // only an answer has one
	}
	h.Response = harMessage{Status: &rec.Status, StatusText: &text, HTTPVersion: rec.Proto, Cookies: []harPair{},
		Headers: harHeaders(rec.RespHeader + rec.RespTrail), RedirectURL: &empty, HeadersSize: -1, BodySize: rec.Resp.Size}
	size := rec.Resp.Size
	if rec.Kind == "websocket" {
		size = 0
		h.Resource, h.Request.PostData, h.Response.Content = "websocket", nil, &harBody{MimeType: "x-unknown"}
		p := &page{limit: math.MaxInt64, whole: true}
		if err := e.webSocket(rec, p); err != nil {
			h.Response.Content.Comment = err.Error()
		}
		for _, m := range p.list {
			f := harFrame{Type: "receive", Opcode: m.Op, Data: string(m.Data),
				Time: float64(rec.Start.Add(time.Duration(m.At)*time.Microsecond).UnixMicro()) / 1e6}
			if m.Client {
				f.Type = "send"
			}
			if m.Op != 1 || !utf8.Valid(m.Data) {
				f.Data = base64.StdEncoding.EncodeToString(m.Data)
			}
			h.Messages = append(h.Messages, f)
		}
	} else {
		h.Response.Content = e.harBody(&rec.Resp, rec.RespHeader)
	}
	if h.Response.Content.Size == nil {
		h.Response.Content.Size = &size
	}
	return h
}

func unescape(s string) string {
	if u, err := url.QueryUnescape(s); err == nil {
		return u
	}
	return s
}

func harHeaders(block string) []harPair {
	out := []harPair{}
	for i, line := range strings.Split(block, "\n") {
		line = strings.TrimRight(line, "\r")
		if i == 0 && !strings.HasPrefix(line, ":") {
			continue // "GET / HTTP/1.1"
		}
		from := 0
		if strings.HasPrefix(line, ":") {
			from = 1 // ":path: /"
		}
		if n := strings.Index(line[from:], ":"); n > 0 {
			out = append(out, harPair{line[:from+n], strings.TrimSpace(line[from+n+1:])})
		}
	}
	return out
}

func (e *Engine) harBody(b *capture.Body, header string) *harBody {
	out := &harBody{MimeType: capture.HeaderValue(header, "Content-Type")}
	if out.MimeType == "" {
		out.MimeType = "application/octet-stream"
	}
	if b.Truncated != "" {
		out.Comment = "not kept completely"
	}
	data, err := e.load(b)
	if err != nil {
		out.Comment = err.Error()
		return out
	}
	if d := content.Decoder(b.Encoding(header), bytes.NewReader(data)); d != nil {
		data, _ = io.ReadAll(io.LimitReader(d, maxInflated+1)) // a cut body still has its start
		if len(data) > maxInflated {
			data, out.Comment = data[:maxInflated], "not kept completely"
		}
		n := int64(len(data))
		out.Size = &n
	}
	if utf8.Valid(data) {
		out.Text = string(data)
	} else {
		out.Text, out.Encoding = base64.StdEncoding.EncodeToString(data), "base64"
	}
	return out
}
