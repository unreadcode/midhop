//go:build !windows

package main

import (
	"bytes"
	"compress/gzip"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"syscall"
	"testing"
	"time"

	"tapira/internal/capture"
	"tapira/internal/control"
)

// tapira runs the program in its own data directory. "ls" and "export" read
// files and nothing else, so the system proxy is out of reach.
func tapira(t *testing.T, home string, args ...string) (stdout, stderr string, code int) {
	t.Helper()
	c := exec.Command(os.Args[0], args...)
	c.Env = append(os.Environ(), "TAPIRA_TEST_MAIN=1", "TAPIRA_HOME="+home)
	var out, errs bytes.Buffer
	c.Stdout, c.Stderr = &out, &errs
	if err := c.Run(); err != nil && c.ProcessState == nil {
		t.Fatal(err)
	}
	return out.String(), errs.String(), c.ProcessState.ExitCode()
}

func newSession(t *testing.T, lim capture.Limits) (home string, s *capture.Store) {
	t.Helper()
	home = t.TempDir()
	s, err := capture.Open(filepath.Join(home, "sessions"), lim)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { s.Close() })
	return home, s
}

func note(s *capture.Store, kind, method, url string, status int, app string, age time.Duration, body string) *capture.Tx {
	tx := s.Begin(kind, "c", method, url)
	tx.Edit(func(r *capture.Record) {
		r.Start = r.Start.Add(-age)
		r.Status, r.App, r.Proto = status, app, "HTTP/1.1"
		r.ReqHeader = method + " / HTTP/1.1\r\nAuthorization: Bearer s3cret-a\r\ncookie: sid=s3cret-b\r\nX-API-Key: s3cret-c\r\nAccept: */*\r\n\r\n"
		r.RespHeader = "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nSet-Cookie: sid=s3cret-d;\r\n\tfolded: s3cret-e\r\nX-Other: kept\r\n\r\n"
	})
	_, _ = tx.RespBody().Write([]byte(body))
	return tx
}

func sample(t *testing.T) (string, *capture.Store) {
	home, s := newSession(t, capture.DefaultLimits)
	note(s, "http", "GET", "https://example.com/Users?id=1", 200, "node", time.Hour, "one").End(nil)
	note(s, "http", "POST", "https://api.example.com/login", 404, "Google Chrome", time.Hour, "two").End(nil)
	note(s, "tunnel", "CONNECT", "https://example.com:443", 200, "node", 0, "").End(nil)
	note(s, "http", "GET", "http://localhost:3000/", 503, "node", 0, "four").End(nil)
	note(s, "http", "GET", "http://notexample.com/a.example.com", 0, "curl", 0, "").End(errors.New("refused"))
	note(s, "http", "GET", "http://example.com/", 599, "curl", 0, "six").End(nil)
	return home, s
}

func ids(t *testing.T, lines string) string {
	t.Helper()
	var out []string
	for line := range strings.Lines(lines) {
		var r capture.Summary
		if err := json.Unmarshal([]byte(line), &r); err != nil {
			t.Fatal(err, line)
		}
		out = append(out, fmt.Sprint(r.ID))
	}
	return strings.Join(out, " ")
}

func TestPick(t *testing.T) {
	home, s := sample(t)
	s.Close()
	for args, want := range map[string]string{
		"":                                 "1 2 3 4 5 6",
		"--host example.com":               "1 3 6",
		"--host EXAMPLE.com:443":           "1 3",
		"--host example.com:80":            "6",
		"--host *.example.com":             "2",
		"--host localhost":                 "4",
		"--host localhost:3000":            "4",
		"--host localhost:80":              "",
		"--status 404":                     "2",
		"--status 5xx":                     "4 6",
		"--status 404-503":                 "2 4",
		"--status 4xx-5XX":                 "2 4 6",
		"--method post":                    "2",
		"--url users":                      "1",
		"--app chrome":                     "2",
		"--failed":                         "2 4 5 6",
		"--since 10m":                      "3 4 5 6",
		"--last 2":                         "5 6",
		"--last 1 --app node":              "4",
		"4 1":                              "1 4",
		"1 --app curl 6 --status 599":      "6",
		"--host example.com --method POST": "",
		s.Dir + " 2":                       "2",
	} {
		out, stderr, code := tapira(t, home, append([]string{"ls", "--json"}, strings.Fields(args)...)...)
		if got := ids(t, out); got != want || code != 0 || stderr != "" {
			t.Errorf("%q: %q, want %q; %d %s", args, got, want, code, stderr)
		}
	}
	out, _, code := tapira(t, home, "ls", "--failed")
	if code != 0 || strings.Count(out, "\n") != 6 || !strings.HasPrefix(out, "ID ") || !strings.Contains(out, "refused") {
		t.Errorf("%d\n%s", code, out)
	}
}

// A mistake must not look like an empty result, or like all requests.
func TestPickMistakes(t *testing.T) {
	home, s := sample(t)
	s.Close()
	for _, args := range [][]string{
		{"--host", ""}, {"--host", "https://example.com/"}, {"--host", "a b"}, {"--status", "abc"}, {"--status", "4x"}, {"--status", "6xx"},
		{"--status", "500-400"}, {"--status", "500-"}, {"--status", ""}, {"--method", "GE T"}, {"--url", ""}, {"--app", " "},
		{"--since", "10"}, {"--since", "-5m"}, {"--last", "0"}, {"--last", "x"}, {"--status", "404", "--status", "500"},
		{"--nonsense"}, {"--host"}, {"4xx"}, {"99999999999999999999"}, {s.Dir, s.Dir},
	} {
		for _, cmd := range []string{"ls", "export"} {
			out, stderr, code := tapira(t, home, append([]string{cmd}, args...)...)
			if code != 2 || out != "" || strings.Count(stderr, "\n") != 1 {
				t.Errorf("%s %q: %d %q %q", cmd, args, code, out, stderr)
			}
		}
	}
	if _, stderr, code := tapira(t, home, "ls", "99"); code != 1 || !strings.Contains(stderr, "no finished request 99") {
		t.Error(code, stderr)
	}
	if out, stderr, code := tapira(t, home, "export", "3"); code != 1 || out != "" || !strings.Contains(stderr, "tunnel") {
		t.Error(code, out, stderr)
	}
	if _, stderr, code := tapira(t, home, "export", "-h"); code != 0 || !strings.Contains(stderr, "not searched") || !strings.Contains(stderr, "-since") {
		t.Error(code, stderr)
	}
}

// imported reads an archive the way the app does.
func imported(t *testing.T, har string) *capture.Store {
	t.Helper()
	_, s := newSession(t, capture.DefaultLimits)
	srv := httptest.NewServer((&control.Engine{Store: s}).Handler())
	defer srv.Close()
	r, err := http.Post(srv.URL+"/har", "application/json", strings.NewReader(har))
	if err != nil {
		t.Fatal(err)
	}
	defer r.Body.Close()
	if b, _ := io.ReadAll(r.Body); r.StatusCode != 200 || strings.Contains(string(b), "error") {
		t.Fatalf("%d %s", r.StatusCode, b)
	}
	return s
}

func TestExport(t *testing.T) {
	home, _ := sample(t) // stays open, as with a running engine
	waitFor(t, func() bool { out, _, _ := tapira(t, home, "ls", "--json"); return strings.Count(out, "\n") == 6 })
	out, stderr, code := tapira(t, home, "export", "--host", "example.com")
	if code != 0 || strings.Count(stderr, "\n") != 1 || !strings.Contains(stderr, "wrote 2 requests; cookies and tokens are in it") {
		t.Fatal(code, stderr)
	}
	back := imported(t, out)
	if back.Count() != 2 || !strings.Contains(out, "s3cret-a") {
		t.Fatal(back.Count(), out)
	}
	waitFor(t, func() bool { r, _, _ := back.Get(1); return r.Resp.Stored == 3 })
	r, _, _ := back.Get(1)
	var body bytes.Buffer
	if err := r.Resp.Copy(back.Dir, &body); err != nil || body.String() != "one" || r.URL != "https://example.com/Users?id=1" || r.App != "node" || r.Status != 200 {
		t.Errorf("%v %q %+v", err, body.String(), r)
	}
	// --last counts what is written, not the tunnel before it.
	if out, _, _ := tapira(t, home, "export", "--app", "node", "--last", "2"); imported(t, out).Count() != 2 {
		t.Error(out)
	}
}

// How a call of gRPC ended is in trailers, or in the last frame of gRPC-Web.
func TestFailedCalls(t *testing.T) {
	home, s := newSession(t, capture.DefaultLimits)
	plain := note(s, "http", "POST", "https://a.test/shop.Orders/grpc", 200, "node", 0, "")
	plain.Edit(func(r *capture.Record) {
		r.Proto = "HTTP/2.0"
		r.RespHeader = ":status: 200\r\ncontent-type: application/grpc\r\n"
		r.RespTrail = "Grpc-Status: 7\r\nGrpc-Message: not%20your account\r\n"
	})
	plain.End(nil)
	last := "grpc-status:7\r\ngrpc-message:not your account"
	web := note(s, "http", "POST", "https://a.test/shop.Orders/web", 200, "node", 0, "\x80\x00\x00\x00"+string(rune(len(last)))+last)
	web.Edit(func(r *capture.Record) {
		r.RespHeader = "HTTP/1.1 200 OK\r\nContent-Type: application/grpc-web+proto\r\n\r\n"
	})
	web.End(nil)
	s.Close()
	if out, _, _ := tapira(t, home, "ls", "--failed"); strings.Count(out, `gRPC 7: "not your account"`) != 2 {
		t.Error(out)
	}
	out, _, _ := tapira(t, home, "export", "--failed")
	back := imported(t, out)
	terms, err := capture.Compile([]capture.Condition{{Field: "state", Op: "is", Value: "error"}})
	if err != nil {
		t.Fatal(err)
	}
	if list, _ := back.List(capture.Filter{Terms: terms}, 0, 10); len(list) != 2 {
		t.Errorf("%d of 2 are still known to have failed: %s", len(list), out)
	}
}

func TestExportFile(t *testing.T) {
	home, s := sample(t)
	s.Close()
	dir := t.TempDir()
	path := filepath.Join(dir, "x.har")
	only := func(want ...string) {
		t.Helper()
		es, _ := os.ReadDir(dir)
		var names []string
		for _, e := range es {
			names = append(names, e.Name())
		}
		if !slices.Equal(names, want) {
			t.Errorf("the directory has %q, want %q", names, want)
		}
	}
	if _, stderr, code := tapira(t, home, "export", "-o", path, "--url", "nowhere"); code != 1 || !strings.Contains(stderr, "no request matches") {
		t.Error(code, stderr)
	}
	only()
	out, stderr, code := tapira(t, home, "export", "1", "-o", path)
	if code != 0 || out != "" || !strings.Contains(stderr, "wrote 1 request to "+path) {
		t.Fatal(code, out, stderr)
	}
	only("x.har")
	if fi, err := os.Stat(path); err != nil || fi.Mode() != 0o600 {
		t.Error(fi.Mode(), err)
	}
	first, _ := os.ReadFile(path)
	if _, stderr, code = tapira(t, home, "export", "-o", path); code != 1 || !strings.Contains(stderr, "--force") {
		t.Error(code, stderr)
	}
	if b, _ := os.ReadFile(path); !bytes.Equal(b, first) {
		t.Error("the file was changed")
	}
	if _, stderr, code = tapira(t, home, "export", "-o", path, "--force"); code != 0 {
		t.Error(code, stderr)
	}
	b, _ := os.ReadFile(path)
	if imported(t, string(b)).Count() != 5 {
		t.Errorf("%s", b)
	}
	if _, stderr, code = tapira(t, home, "export", "-o", dir, "--force"); code != 1 || !strings.Contains(stderr, "not a file") {
		t.Error(code, stderr)
	}
	// Nothing is left of a file that could not be completed.
	if err := writePrivate(filepath.Join(dir, "y.har"), false, func(w io.Writer) error {
		_, _ = w.Write([]byte("half"))
		return io.ErrUnexpectedEOF
	}); err != io.ErrUnexpectedEOF {
		t.Error(err)
	}
	if err := writePrivate(filepath.Join(dir, "y.har"), false, func(w io.Writer) error {
		_ = syscall.Kill(os.Getpid(), syscall.SIGTERM)
		for range 1000 {
			if _, err := w.Write([]byte("half")); err != nil {
				return err
			}
			time.Sleep(5 * time.Millisecond)
		}
		return nil
	}); err != errInterrupted {
		t.Error(err)
	}
	only("x.har")
}

func TestExportRedacted(t *testing.T) {
	home, s := sample(t)
	s.Close()
	out, stderr, code := tapira(t, home, "export", "--redact")
	if code != 0 || strings.Contains(out, "s3cret") || strings.Contains(out, "sid") || strings.Count(out, control.Redacted) != 5*5 {
		t.Error(code, out)
	}
	if !strings.Contains(out, `"value":"kept"`) || !strings.Contains(out, `"value":"*/*"`) || !strings.Contains(stderr, "redacted") {
		t.Error(stderr, out)
	}
	imported(t, out)
}

func TestExportCutBody(t *testing.T) {
	lim := capture.DefaultLimits
	lim.Body = 4
	home, s := newSession(t, lim)
	note(s, "http", "GET", "http://a.test/", 200, "", 0, "123456789").End(nil)
	s.Close()
	out, stderr, code := tapira(t, home, "export")
	if code != 0 || !strings.Contains(stderr, "(1 with content that was not kept completely)") ||
		!strings.Contains(out, `"text":"1234"`) || !strings.Contains(out, `"comment":"not kept completely"`) || !strings.Contains(out, `"size":9`) {
		t.Error(code, stderr, out)
	}
	imported(t, out)
}

// What unpacks to more than is kept in memory is cut, and says so.
func TestExportLargeCompressed(t *testing.T) {
	for _, n := range []int{100, 340000} {
		var packed bytes.Buffer
		text := "[0" + strings.Repeat(`,{"id":1,"name":"some item with a name","ok":true}`, n) + "]"
		w := gzip.NewWriter(&packed)
		_, _ = w.Write([]byte(text))
		_ = w.Close()
		home, s := newSession(t, capture.DefaultLimits)
		tx := s.Begin("http", "c", "GET", "https://a.test/list")
		tx.Edit(func(r *capture.Record) {
			r.Status, r.Proto = 200, "HTTP/1.1"
			r.ReqHeader = "GET /list HTTP/1.1\r\n\r\n"
			r.RespHeader = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Encoding: gzip\r\n\r\n"
		})
		_, _ = tx.RespBody().Write(packed.Bytes())
		tx.End(nil)
		s.Close()
		out, stderr, _ := tapira(t, home, "export", "-o", "-")
		var har struct {
			Log struct {
				Entries []struct {
					Response struct {
						BodySize int64
						Content  struct {
							Size          int64
							Text, Comment string
						}
					}
				}
			}
		}
		if err := json.Unmarshal([]byte(out), &har); err != nil {
			t.Fatal(err)
		}
		resp := har.Log.Entries[0].Response
		c := resp.Content
		whole := len(c.Text) == len(text)
		if whole != (n == 100) || whole == strings.Contains(stderr, "not kept completely") || whole != (c.Comment == "") {
			t.Errorf("%d of %d bytes, comment %q, %q", len(c.Text), len(text), c.Comment, stderr)
		}
		if c.Size != int64(len(c.Text)) || resp.BodySize != int64(packed.Len()) {
			t.Errorf("size %d, text %d; body %d, packed %d", c.Size, len(c.Text), resp.BodySize, packed.Len())
		}
	}
}

// Names and errors come from the other side, and must not steer the terminal.
func TestListEscapes(t *testing.T) {
	home, s := newSession(t, capture.DefaultLimits)
	tx := s.Begin("http", "c", "POST", "https://a.test/注文")
	tx.Edit(func(r *capture.Record) {
		r.Status, r.Proto = 200, "HTTP/1.1"
		r.ReqHeader = "POST /rpc HTTP/1.1\r\nContent-Type: application/json\r\n\r\n"
		r.RespHeader = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n\r\n"
	})
	_, _ = tx.ReqBody().Write([]byte(`{"jsonrpc":"2.0","id":1,"method":"\u001b]0;pwned\u0007\u001b[2J\nfake line"}`))
	_, _ = tx.RespBody().Write([]byte(`{"jsonrpc":"2.0","id":1,"result":1}`))
	tx.End(errors.New("\x1b[31mred\nfake line"))
	s.Close()
	out, _, _ := tapira(t, home, "ls")
	if strings.ContainsAny(out, "\x1b\a") || strings.Count(out, "\n") != 3 {
		t.Errorf("%q", out)
	}
	if !strings.Contains(out, "https://a.test/注文  \"") {
		t.Errorf("plain text is quoted: %q", out)
	}
}

func TestExportNothing(t *testing.T) {
	home := t.TempDir()
	if out, stderr, code := tapira(t, home, "export"); code != 1 || out != "" || stderr == "" {
		t.Error("no session:", code, out, stderr)
	}
	home, s := newSession(t, capture.DefaultLimits)
	note(s, "http", "GET", "http://a.test/", 200, "", 0, "") // runs
	if out, stderr, code := tapira(t, home, "export"); code != 1 || out != "" || !strings.Contains(stderr, "no request matches") {
		t.Error("empty session:", code, out, stderr)
	}
	if out, _, code := tapira(t, home, "ls", "--json"); code != 0 || out != "" {
		t.Error("empty session:", code, out)
	}
}

// "tapira export | head" ends as quietly as other programs do.
func TestExportBrokenPipe(t *testing.T) {
	home, s := newSession(t, capture.DefaultLimits)
	for range 20 {
		note(s, "http", "GET", "http://a.test/", 200, "", 0, strings.Repeat("x", 100_000)).End(nil)
	}
	s.Close()
	c := exec.Command(os.Args[0], "export")
	c.Env = append(os.Environ(), "TAPIRA_TEST_MAIN=1", "TAPIRA_HOME="+home)
	var errs bytes.Buffer
	c.Stderr = &errs
	out, err := c.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := c.Start(); err != nil {
		t.Fatal(err)
	}
	_, _ = io.ReadFull(out, make([]byte, 10))
	out.Close()
	_ = c.Wait()
	if ws := c.ProcessState.Sys().(syscall.WaitStatus); !ws.Signaled() || ws.Signal() != syscall.SIGPIPE || errs.Len() > 0 {
		t.Error(c.ProcessState, errs.String())
	}
}

func TestExportToTerminal(t *testing.T) {
	home, s := sample(t)
	s.Close()
	tty, err := os.OpenFile("/dev/ptmx", os.O_RDWR, 0)
	if err != nil {
		t.Skip(err)
	}
	defer tty.Close()
	null, err := os.OpenFile(os.DevNull, os.O_WRONLY, 0)
	if err != nil {
		t.Fatal(err)
	}
	defer null.Close()
	for f, want := range map[*os.File]int{tty: 2, null: 0} {
		c := exec.Command(os.Args[0], "export")
		c.Env = append(os.Environ(), "TAPIRA_TEST_MAIN=1", "TAPIRA_HOME="+home)
		var errs bytes.Buffer
		c.Stdout, c.Stderr = f, &errs
		_ = c.Run()
		if c.ProcessState.ExitCode() != want || want == 2 && !strings.Contains(errs.String(), "-o file.har") {
			t.Error(f.Name(), c.ProcessState, errs.String())
		}
	}
}
