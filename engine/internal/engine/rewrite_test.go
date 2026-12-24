package engine

import (
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"midhop/internal/capture"
	"midhop/internal/rules"
)

func TestEditHeader(t *testing.T) {
	raw := "GET / HTTP/1.1\r\nhOst: a\r\nX-One: 1\r\n folded\r\nx-one: 2\r\nZ: 9\r\n\r\n"
	for _, c := range []struct{ op, field, want string }{
		{"set", "X-One", "GET / HTTP/1.1\r\nhOst: a\r\nX-One: new\r\nZ: 9\r\n\r\n"},
		{"set", "New", strings.TrimSuffix(raw, "\r\n") + "New: new\r\n\r\n"},
		{"add", "Z", strings.TrimSuffix(raw, "\r\n") + "Z: new\r\n\r\n"},
		{"remove", "x-ONE", "GET / HTTP/1.1\r\nhOst: a\r\nZ: 9\r\n\r\n"},
		{"remove", "none", raw},
	} {
		got := string(editHeader([]byte(raw), []*rules.Rule{{Op: c.op, Field: c.field, Value: "new"}}))
		if got != c.want {
			t.Errorf("%s %s:\n%q, want\n%q", c.op, c.field, got, c.want)
		}
	}
	bare := string(editHeader([]byte("HTTP/1.1 200 OK\n\n"), []*rules.Rule{{Op: "add", Field: "A", Value: "b"}}))
	if bare != "HTTP/1.1 200 OK\nA: b\r\n\n" {
		t.Errorf("%q", bare)
	}
}

// Rules work alike over both protocols, for a server that answers and for one
// that does not exist.
func TestRules(t *testing.T) {
	file := filepath.Join(t.TempDir(), "users.json")
	if err := os.WriteFile(file, []byte(`{"mock":true}`), 0o600); err != nil {
		t.Fatal(err)
	}
	for _, h2 := range []bool{false, true} {
		t.Run(fmt.Sprintf("h2=%v", h2), func(t *testing.T) {
			var asked []string
			l := newLab(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				asked = append(asked, r.URL.Path)
				w.Header().Set("X-Server", "real")
				fmt.Fprintf(w, "%s|%s|%s", r.Host, r.Header.Get("X-Env"), r.Header.Get("X-Drop"))
			}), h2, true, capture.DefaultLimits)
			l.e.Rules = new(rules.Set)
			err := l.e.Rules.Replace([]rules.Rule{
				{Name: "mock", On: true, Kind: rules.MapLocal, URL: "*/users", File: file, Status: 201},
				{Name: "gone", On: true, Kind: rules.MapLocal, URL: "*/gone", File: file + ".none"},
				{Name: "env", On: true, Kind: rules.Header, URL: "example.com/*", Op: "set", Field: "X-Env", Value: "test"},
				{Name: "drop", On: true, Kind: rules.Header, URL: "example.com/*", Op: "remove", Field: "X-Drop"},
				{Name: "host", On: true, Kind: rules.Header, URL: "example.com/*", Op: "set", Field: "Host", Value: "other.test"},
				{Name: "server", On: true, Kind: rules.Header, URL: "*", Op: "set", Field: "X-Server", Value: "changed", Response: true},
			})
			if err != nil {
				t.Fatal(err)
			}
			c := l.client(h2)
			do := func(method, url, body string) (*http.Response, string) {
				t.Helper()
				req, _ := http.NewRequest(method, url, strings.NewReader(body))
				req.Header.Set("X-Drop", "secret")
				resp, err := c.Do(req)
				if err != nil {
					t.Fatal(err)
				}
				defer resp.Body.Close()
				b, _ := io.ReadAll(resp.Body)
				return resp, string(b)
			}
			resp, body := do("GET", "https://example.com/a", "")
			if body != "other.test|test|" || resp.Header.Get("X-Server") != "changed" {
				t.Errorf("%q %v", body, resp.Header)
			}
			resp, body = do("POST", "https://example.com/users?x=1", "sent")
			if body != `{"mock":true}` || resp.StatusCode != 201 || resp.Header.Get("Content-Type") != "application/json" || resp.Header.Get("X-Server") != "changed" {
				t.Errorf("%q %d %v", body, resp.StatusCode, resp.Header)
			}
			if resp, body = do("GET", "https://example.com/gone", ""); resp.StatusCode != 500 || !strings.Contains(body, "map local") {
				t.Errorf("%q %d", body, resp.StatusCode)
			}
			if len(asked) != 1 {
				t.Errorf("the server was asked for %q", asked)
			}
			rec, _, err := l.e.Store.Get(2)
			if err != nil || strings.Join(rec.Rules, ",") != "mock,env,drop,host,server" || rec.Req.Size != 4 || rec.Resp.Size != 13 || strings.Contains(rec.ReqHeader, "secret") {
				t.Errorf("%+v %v", rec, err)
			}

			// The stand-in accepts any CONNECT and hangs up on unknown hosts.
			c = l.client(false)
			if resp, body = do("GET", "https://nowhere.test/users", ""); body != `{"mock":true}` {
				t.Errorf("%q %d", body, resp.StatusCode)
			}
			if resp, _ = do("GET", "https://nowhere.test/else", ""); resp.StatusCode != 502 {
				t.Errorf("got %d for a server that does not exist", resp.StatusCode)
			}
		})
	}
}

// Without an upstream the connection itself fails, before any TLS.
func TestMapLocalWithoutServer(t *testing.T) {
	file := filepath.Join(t.TempDir(), "a.txt")
	if err := os.WriteFile(file, []byte("local"), 0o600); err != nil {
		t.Fatal(err)
	}
	l := newLab(t, http.NotFoundHandler(), false, false, capture.DefaultLimits)
	l.e.Rules = new(rules.Set)
	if err := l.e.Rules.Replace([]rules.Rule{{On: true, Kind: rules.MapLocal, URL: "127.0.0.1:1/*", File: file}}); err != nil {
		t.Fatal(err)
	}
	for _, scheme := range []string{"http", "https"} {
		resp, err := l.client(false).Post(scheme+"://127.0.0.1:1/x", "text/plain", strings.NewReader("body"))
		if err != nil {
			t.Fatal(err)
		}
		b, _ := io.ReadAll(resp.Body)
		resp.Body.Close()
		if string(b) != "local" {
			t.Errorf("%s: %q", scheme, b)
		}
	}
}

func TestLocalAnswerHeadersAreTheSameInBothVersions(t *testing.T) {
	l := newLab(t, http.NotFoundHandler(), true, true, capture.DefaultLimits)
	file := filepath.Join(t.TempDir(), "a.json")
	_ = os.WriteFile(file, []byte("{}"), 0o600)
	l.e.Rules = new(rules.Set)
	if err := l.e.Rules.Replace([]rules.Rule{
		{On: true, Kind: rules.MapLocal, URL: "*", File: file},
		{On: true, Kind: rules.Header, URL: "*", Response: true, Op: "set", Field: "Date", Value: "then"},
		{On: true, Kind: rules.Header, URL: "*", Response: true, Op: "remove", Field: "Content-Type"},
	}); err != nil {
		t.Fatal(err)
	}
	for _, h2 := range []bool{false, true} {
		resp, err := l.client(h2).Get("https://example.com/")
		if err != nil {
			t.Fatal(err)
		}
		resp.Body.Close()
		if got := fmt.Sprint(resp.Header["Date"], resp.Header["Content-Type"]); got != "[then] []" {
			t.Errorf("h2=%v: %s", h2, got)
		}
	}
}
