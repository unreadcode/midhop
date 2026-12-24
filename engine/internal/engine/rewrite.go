package engine

import (
	"bytes"
	"errors"
	"fmt"
	"io"
	"mime"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"time"

	"midhop/internal/capture"
	"midhop/internal/rules"
)

// editHeader applies rules to a raw header block. Fields that no rule names
// keep their bytes, order and case; a changed field keeps its place.
func editHeader(raw []byte, edits []*rules.Rule) []byte {
	for _, r := range edits {
		at := len(raw) - 1 // before the empty line
		if bytes.HasSuffix(raw, []byte("\r\n")) {
			at--
		}
		if r.Op != "add" {
			if i := fieldAt(raw, r.Field); i >= 0 {
				raw = rewriteHeader(raw, "", r.Field)
				at = i
			}
		}
		if r.Op != "remove" {
			line := r.Field + ": " + r.Value + "\r\n"
			raw = bytes.Join([][]byte{raw[:at], raw[at:]}, []byte(line))
		}
	}
	return raw
}

// fieldAt returns where the first field of this name starts, or -1.
func fieldAt(raw []byte, name string) int {
	at := 0
	for i, line := range bytes.SplitAfter(raw, []byte("\n")) {
		if n, _, ok := bytes.Cut(line, []byte(":")); i > 0 && ok && bytes.EqualFold(bytes.TrimSpace(n), []byte(name)) {
			return at
		}
		at += len(line)
	}
	return -1
}

// editFields does the same for HTTP/2, where the order is not kept anyway.
func editFields(h http.Header, edits []*rules.Rule) {
	for _, r := range edits {
		switch r.Op {
		case "set":
			h.Set(r.Field, r.Value)
		case "add":
			h.Add(r.Field, r.Value)
		case "remove":
			h.Del(r.Field)
		}
	}
}

func noteRules(tx *capture.Tx, h rules.Hit) {
	if len(h.RuleNames) > 0 {
		tx.Edit(func(r *capture.Record) { r.Rules, r.SentTo = h.RuleNames, h.To })
	}
}

var errBlocked = errors.New("blocked by a rule")

// blockedText is the content of the answer, if there is one.
func blockedText(r *rules.Rule) string { return "midhop: " + errBlocked.Error() + "\n" }

// delay holds a request back. It returns false if the engine stops or, as far
// as that is known, the client is gone.
func (e *Engine) delay(r *rules.Rule, gone <-chan struct{}) bool {
	if r == nil || r.Delay == 0 {
		return true
	}
	t := time.NewTimer(time.Duration(r.Delay) * time.Millisecond)
	defer t.Stop()
	select {
	case <-t.C:
		return true
	case <-gone:
	case <-e.quit:
	}
	return false
}

// slowed limits the speed at which a body can be read, if a rule says so.
func (e *Engine) slowed(r *rules.Rule, body io.Reader) io.Reader {
	if r == nil || r.Rate == 0 {
		return body
	}
	return &slowReader{r: body, rate: float64(r.Rate) * 1000, quit: e.quit}
}

type slowReader struct {
	r     io.Reader
	rate  float64 // bytes per second
	quit  <-chan struct{}
	ready time.Time // when the next piece may follow
}

func (s *slowReader) Read(p []byte) (int, error) {
	if wait := time.Until(s.ready); wait > 0 {
		t := time.NewTimer(wait)
		defer t.Stop()
		select {
		case <-t.C:
		case <-s.quit:
			return 0, net.ErrClosed
		}
	}
	// Small pieces, twenty times a second, look like a slow line.
	n, err := s.r.Read(p[:min(len(p), max(1, int(s.rate/20)))])
	now := time.Now()
	if s.ready.Before(now) {
		s.ready = now // no credit for a pause
	}
	s.ready = s.ready.Add(time.Duration(float64(n) / s.rate * float64(time.Second)))
	return n, err
}

// localFile is an answer that comes from this machine.
type localFile struct {
	io.ReadCloser
	size   int64
	status int
	mime   string
}

// openLocal never fails: a problem with the file becomes the answer, so that
// it shows up where the user looks.
func (e *Engine) openLocal(r, slow *rules.Rule) (localFile, error) {
	var f *os.File
	st, err := os.Stat(r.File) // first, because opening a pipe would wait for its other end
	if err == nil && !st.Mode().IsRegular() {
		err = fmt.Errorf("%s is not a file", r.File)
	}
	if err == nil {
		f, err = os.Open(r.File)
	}
	if err == nil {
		if st, err = f.Stat(); err != nil {
			f.Close()
		}
	}
	if err != nil {
		err = fmt.Errorf("map local: %w", err)
		msg := []byte(err.Error() + "\n")
		return localFile{io.NopCloser(bytes.NewReader(msg)), int64(len(msg)), http.StatusInternalServerError, "text/plain; charset=utf-8"}, err
	}
	l := localFile{struct {
		io.Reader
		io.Closer
	}{e.slowed(slow, f), f}, st.Size(), r.Status, r.Type}
	if l.status == 0 {
		l.status = http.StatusOK
	}
	if l.mime == "" {
		l.mime = mime.TypeByExtension(filepath.Ext(r.File))
	}
	if l.mime == "" {
		l.mime = "application/octet-stream"
	}
	return l, nil
}

// takeBody reads a request that no server gets. Closing the connection with a
// part of it unread could cost the client the answer.
func (s *session) takeBody(req *http.Request, tx *capture.Tx) error {
	if req.Body == nil || req.Body == http.NoBody {
		return nil
	}
	if req.Header.Get("Expect") != "" {
		_, _ = io.WriteString(s.conn, "HTTP/1.1 100 Continue\r\n\r\n")
	}
	_, err := io.Copy(tx.ReqBody(), req.Body)
	return err
}

// answerBlocked refuses a request, or hangs up.
func (s *session) answerBlocked(req *http.Request, hit rules.Hit, tx *capture.Tx) {
	if code := hit.Block.Status; code != 0 && s.takeBody(req, tx) == nil {
		text := blockedText(hit.Block)
		raw := editHeader(fmt.Appendf(nil, "HTTP/1.1 %d %s\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: %d\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n",
			code, http.StatusText(code), len(text)), hit.Resp)
		tx.Edit(func(r *capture.Record) { r.Status, r.RespHeader, r.FirstByte = code, string(raw), tx.Since() })
		if req.Method != http.MethodHead {
			raw = append(raw, text...)
			_, _ = io.WriteString(tx.RespBody(), text)
		}
		_, _ = s.conn.Write(raw)
	}
	tx.End(errBlocked)
}

// answerLocal replies from a file. It reports whether the connection can
// carry another request.
func (s *session) answerLocal(req *http.Request, hit rules.Hit, tx *capture.Tx) bool {
	if err := s.takeBody(req, tx); err != nil {
		tx.End(err)
		return false
	}
	l, lerr := s.e.openLocal(hit.Local, hit.Slow)
	defer l.Close()
	keep := !req.Close && req.ProtoAtLeast(1, 1)
	head := fmt.Sprintf("HTTP/1.1 %d %s\r\nContent-Type: %s\r\nContent-Length: %d\r\nCache-Control: no-store\r\n",
		l.status, http.StatusText(l.status), l.mime, l.size)
	if !keep {
		head += "Connection: close\r\n"
	}
	raw := editHeader([]byte(head+"\r\n"), hit.Resp)
	tx.Edit(func(r *capture.Record) { r.Status, r.RespHeader, r.FirstByte = l.status, string(raw), tx.Since() })
	_, err := s.conn.Write(raw)
	if err == nil && req.Method != http.MethodHead {
		err = l.send(s.conn, func() error { return nil }, tx)
	}
	if err != nil {
		tx.End(err)
		return false
	}
	tx.End(lerr)
	return keep
}

// send writes exactly the announced number of bytes, or fails.
func (l localFile) send(w io.Writer, flush func() error, tx *capture.Tx) error {
	n := &counter{w: w}
	if err := stream(n, flush, io.LimitReader(l, l.size), tx.RespBody()); err != nil {
		return err
	}
	if n.n != l.size {
		return fmt.Errorf("map local: %w", io.ErrUnexpectedEOF) // it shrank meanwhile
	}
	return nil
}

type counter struct {
	w io.Writer
	n int64
}

func (c *counter) Write(p []byte) (int, error) {
	n, err := c.w.Write(p)
	c.n += int64(n)
	return n, err
}
