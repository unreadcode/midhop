package control

import (
	"bufio"
	"bytes"
	"cmp"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"strings"
	"time"

	"tapira/internal/capture"
)

// harIn is what is read of an entry. Tools leave out much, and use -1 for
// what they do not know.
type harIn struct {
	Started string  `json:"startedDateTime"`
	Time    float64 `json:"time"`
	Request struct {
		Method      string    `json:"method"`
		URL         string    `json:"url"`
		HTTPVersion string    `json:"httpVersion"`
		Headers     []harPair `json:"headers"`
		PostData    *struct {
			MimeType string    `json:"mimeType"`
			Text     string    `json:"text"`
			Encoding string    `json:"encoding"`
			Params   []harPair `json:"params"`
		} `json:"postData"`
	} `json:"request"`
	Response struct {
		Status      int       `json:"status"`
		StatusText  string    `json:"statusText"`
		HTTPVersion string    `json:"httpVersion"`
		Headers     []harPair `json:"headers"`
		Content     struct {
			Size     float64 `json:"size"`
			Text     string  `json:"text"`
			Encoding string  `json:"encoding"`
		} `json:"content"`
		Error string `json:"_error"`
	} `json:"response"`
	Timings struct {
		Blocked float64 `json:"blocked"`
		DNS     float64 `json:"dns"`
		Connect float64 `json:"connect"`
		SSL     float64 `json:"ssl"`
		Send    float64 `json:"send"`
		Wait    float64 `json:"wait"`
	} `json:"timings"`
	Server   string         `json:"serverIPAddress"`
	Setup    *capture.Setup `json:"_setup"`
	Reused   bool           `json:"_reused"`
	App      string         `json:"_app"`
	Error    string         `json:"_error"`
	Resource string         `json:"_resourceType"`
	Messages []harFrame     `json:"_webSocketMessages"`
}

// importHAR adds the requests of an HTTP Archive to the list. What comes
// before a damaged place is kept. It holds one entry in memory at a time.
func (e *Engine) importHAR(w http.ResponseWriter, r *http.Request) {
	name, count, first := r.URL.Query().Get("name"), 0, int64(0)
	err := readHAR(r.Body, func(h *harIn) error {
		rec, req, resp, ok := h.record(name)
		if !ok {
			return nil
		}
		id, err := e.Store.Import(r.Context(), rec, req, resp)
		if err != nil {
			return err
		}
		if count++; count == 1 {
			first = id
		}
		return nil
	})
	// The client reads the answer only once it has sent the whole file.
	_, _ = io.Copy(io.Discard, r.Body)
	if count == 0 {
		if err == nil {
			err = errors.New("the file holds no requests")
		}
		fail(w, http.StatusBadRequest, err)
		return
	}
	out := map[string]any{"count": count, "first": first}
	if err != nil {
		out["error"] = err.Error()
	}
	send(w, out)
}

// readHAR calls f with each entry.
func readHAR(r io.Reader, f func(*harIn) error) error {
	br := bufio.NewReaderSize(r, 64<<10)
	if b, _ := br.Peek(3); bytes.Equal(b, []byte("\xef\xbb\xbf")) {
		_, _ = br.Discard(3)
	}
	d := json.NewDecoder(br)
	found := false
	err := members(d, func(name string) (bool, error) {
		if name != "log" {
			return false, nil
		}
		return true, members(d, func(name string) (bool, error) {
			if name != "entries" {
				return false, nil
			}
			if t, err := d.Token(); err != nil || t != json.Delim('[') {
				return true, cmp.Or(err, errNoHAR)
			}
			found = true
			for d.More() {
				h := new(harIn)
				err := d.Decode(h)
				// An odd value in one entry does not spoil the others.
				if odd := new(json.UnmarshalTypeError); err != nil && !errors.As(err, &odd) {
					return true, err
				}
				if err := f(h); err != nil {
					return true, err
				}
			}
			_, err := d.Token()
			return true, err
		})
	})
	if !found && (err == nil || !errors.Is(err, io.ErrUnexpectedEOF)) {
		return errNoHAR
	}
	if errors.Is(err, io.EOF) || errors.Is(err, io.ErrUnexpectedEOF) {
		return errors.New("the file ends too early")
	}
	return err
}

var errNoHAR = errors.New("this is not a HAR file")

// members calls f with each name in an object. If f does not read the value,
// it returns false.
func members(d *json.Decoder, f func(name string) (bool, error)) error {
	if t, err := d.Token(); err != nil || t != json.Delim('{') {
		return cmp.Or(err, errNoHAR)
	}
	for d.More() {
		t, err := d.Token()
		if err != nil {
			return err
		}
		name, _ := t.(string)
		read, err := f(name)
		if err == nil && !read {
			err = d.Decode(new(json.RawMessage))
		}
		if err != nil {
			return err
		}
	}
	_, err := d.Token()
	return err
}

// record turns an entry into a record. It is not ok for what did not go over
// the network, such as "data:" addresses.
func (h *harIn) record(file string) (r capture.Record, req, resp []byte, ok bool) {
	u, err := url.Parse(h.Request.URL)
	if err != nil || u.Host == "" {
		return r, nil, nil, false
	}
	r.Kind = "http"
	switch strings.ToLower(u.Scheme) {
	case "http", "https":
	case "ws", "wss":
		r.Kind, u.Scheme = "websocket", "http"+strings.ToLower(u.Scheme)[2:]
	default:
		return r, nil, nil, false
	}
	if h.Resource == "websocket" || h.Messages != nil {
		r.Kind = "websocket"
	}
	u.Fragment, u.RawFragment = "", ""
	r.URL, r.Method = u.String(), cmp.Or(strings.ToUpper(h.Request.Method), "GET")
	if r.Start, err = time.Parse(time.RFC3339Nano, h.Started); err != nil {
		r.Start = time.Now()
	}
	// The file is shown where captured requests name their program.
	switch r.App = h.App; {
	case r.App == "":
		r.App = file
	case file != "" && r.App != file && !strings.HasSuffix(r.App, "("+file+")"):
		r.App += " (" + file + ")"
	}
	r.Duration = micros(h.Time)
	t := &h.Timings
	r.FirstByte = min(micros(t.Blocked)+micros(t.DNS)+micros(t.Connect)+micros(t.Send)+micros(t.Wait), r.Duration)
	if r.Setup, r.Reused = h.Setup, h.Reused; r.Setup == nil && !r.Reused && micros(t.Connect) > 0 {
		tls := min(micros(t.SSL), micros(t.Connect))
		r.Setup = &capture.Setup{At: micros(t.Blocked), DNS: micros(t.DNS), Connect: micros(t.Connect) - tls, TLS: tls}
	}
	if h.Server != "" {
		port := u.Port()
		if port == "" {
			port = map[string]string{"http": "80", "https": "443"}[u.Scheme]
		}
		r.Server = net.JoinHostPort(strings.Trim(h.Server, "[]"), port)
	}
	r.Status, r.Error = h.Response.Status, cmp.Or(h.Error, h.Response.Error)
	if r.Status <= 0 || r.Status > 999 {
		r.Status, r.FirstByte = 0, 0 // nothing came back
	}
	r.Proto = proto(cmp.Or(h.Response.HTTPVersion, h.Request.HTTPVersion))
	r.ReqHeader = headerBlock(r.Method+" "+u.RequestURI()+" "+proto(h.Request.HTTPVersion), h.Request.Headers)
	if r.Status > 0 {
		text := cmp.Or(h.Response.StatusText, http.StatusText(r.Status))
		r.RespHeader = headerBlock(strings.TrimSpace(fmt.Sprintf("%s %d %s", r.Proto, r.Status, oneLine(text))), h.Response.Headers)
	}

	if r.Kind == "websocket" {
		for _, m := range h.Messages {
			data := []byte(m.Data)
			if m.Opcode != 1 {
				data = unpack(m.Data, "base64")
			}
			at := int64(m.Time*1e6) - r.Start.UnixMicro()
			f := capture.Frame{At: max(at, 0), Client: m.Type == "send", Fin: true, Op: m.Opcode & 15, Len: int64(len(data))}
			if f.Op == 0 {
				f.Op = 1
			}
			r.Frames = append(r.Frames, f)
			if f.Client {
				req = append(req, data...)
			} else {
				resp = append(resp, data...)
			}
		}
		return r, req, resp, true
	}
	if p := h.Request.PostData; p != nil {
		if req = unpack(p.Text, p.Encoding); len(req) == 0 && len(p.Params) > 0 {
			var parts []string
			for _, v := range p.Params {
				parts = append(parts, url.QueryEscape(v.Name)+"="+url.QueryEscape(v.Value))
			}
			req = []byte(strings.Join(parts, "&"))
		}
	}
	c := &h.Response.Content
	if resp = unpack(c.Text, c.Encoding); len(resp) == 0 && c.Size > 0 {
		r.Resp.Size, r.Resp.Truncated = int64(c.Size), "import"
	}
	return r, req, resp, true
}

func micros(ms float64) int64 {
	if !(ms > 0) || ms > 1e12 { // also not a number
		return 0
	}
	return int64(ms * 1000)
}

// unpack returns the bytes that a text stands for.
func unpack(text, encoding string) []byte {
	if strings.EqualFold(encoding, "base64") {
		if b, err := base64.StdEncoding.DecodeString(text); err == nil {
			return b
		}
	}
	return []byte(text)
}

// proto gives the version the name it has in captured requests.
func proto(s string) string {
	switch v := strings.ToLower(strings.TrimSpace(s)); v {
	case "h2", "http/2", "http/2.0", "h2c":
		return "HTTP/2.0"
	case "h3", "http/3", "http/3.0":
		return "HTTP/3.0"
	case "http/1.0":
		return "HTTP/1.0"
	default:
		return "HTTP/1.1"
	}
}

func oneLine(s string) string { return strings.NewReplacer("\r", " ", "\n", " ").Replace(s) }

// headerBlock writes fields the way captured ones look. start is left out if
// there are the pseudo fields of HTTP/2.
func headerBlock(start string, list []harPair) string {
	var b strings.Builder
	if len(list) == 0 || !strings.HasPrefix(list[0].Name, ":") {
		b.WriteString(start + "\r\n")
	}
	for _, f := range list {
		name := strings.TrimSpace(oneLine(f.Name))
		if name == "" {
			continue
		}
		// Browsers join several fields of one name by a line break.
		for v := range strings.SplitSeq(f.Value, "\n") {
			b.WriteString(name + ": " + strings.TrimSpace(oneLine(v)) + "\r\n")
		}
	}
	return b.String() + "\r\n"
}
