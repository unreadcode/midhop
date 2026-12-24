package engine

import (
	"net/http"
	"strings"
	"testing"

	"midhop/internal/rules"
)

func TestScripts(t *testing.T) {
	both(t, func(t *testing.T, l *lab, c *http.Client) {
		setRules(t, l,
			rules.Rule{Name: "js", Kind: rules.Script, URL: "example.com/api/*", Script: `
function onRequest(request) {
  const data = JSON.parse(request.body || '{}');
  data.added = true;
  request.body = JSON.stringify(data);
  request.url = request.url.replace('/api/', '/real/');
  request.headers.set('X-A', 'script');
}
function onResponse(response, request) {
  console.log('asked with', request.headers.get('X-Own'), request.url);
  const data = JSON.parse(response.body);
  data.items = [1];
  response.status = 203;
  response.headers.set('X-New', 'yes');
  response.headers.delete('Etag');
  response.body = JSON.stringify(data);
}`},
			rules.Rule{Name: "after", Kind: rules.Body, URL: "example.com/api/*", Response: true, Find: "items", Value: "things"},
			rules.Rule{Name: "bad", Kind: rules.Script, URL: "example.com/bad", Script: "function onRequest(r) { r.url = 'ftp://x/' }\nfunction onResponse(r) { r.status = 200; r.body = 'lost'; oops() }"},
			rules.Rule{Name: "idle", Kind: rules.Script, URL: "example.com/idle", Script: "function onResponse(r) { r.body }"},
			rules.Rule{Name: "zip", Kind: rules.Script, URL: "example.com/gzip", Script: "function onResponse(r) { r.body = r.body.length + '' }"},
			rules.Rule{Name: "none", Kind: rules.Script, URL: "example.com/none", Script: "function onResponse(r) { r.status = 200; r.body = 'some' }"},
			rules.Rule{Name: "gone", Kind: rules.Script, URL: "example.com/gone", Script: "function onResponse(r) { r.status = 204 }"},
			rules.Rule{Name: "head", Kind: rules.Script, URL: "example.com/head", Script: "function onResponse(r) { r.headers.set('X-New', 'yes'); r.body = 'no' }"},
		)
		resp, body := send(t, c, "POST", "/api/x?q=1", strings.NewReader(`{"a":1}`), "X-Own", "o")
		got := resp.Header.Get("X-Got")
		if resp.StatusCode != 203 || body != `{"a":1,"added":true,"things":[1]}` || resp.Header.Get("X-New") != "yes" || resp.Header.Get("Etag") != "" {
			t.Errorf("%d %q %v", resp.StatusCode, body, resp.Header)
		}
		if !strings.Contains(got, "POST /real/x?q=1 host=example.com len=20 ") || !strings.Contains(got, "a=script") {
			t.Errorf("%q", got)
		}
		// A script that fails changes nothing.
		if resp, body = send(t, c, "POST", "/bad", strings.NewReader("same")); resp.StatusCode != 200 || body != "same" {
			t.Errorf("%d %q", resp.StatusCode, body)
		}
		if resp, body = send(t, c, "POST", "/idle", strings.NewReader("same")); body != "same" || resp.Header.Get("Etag") != "e" {
			t.Errorf("%q", body)
		}
		if resp, body = send(t, c, "GET", "/gzip", nil, "Accept-Encoding", "gzip"); body != "900" || resp.Header.Get("Content-Encoding") != "" {
			t.Errorf("%q %v", body, resp.Header)
		}
		if resp, body = send(t, c, "GET", "/none", nil); resp.StatusCode != 200 || body != "some" {
			t.Errorf("%d %q", resp.StatusCode, body)
		}
		if resp, body = send(t, c, "POST", "/gone", strings.NewReader("x")); resp.StatusCode != 204 || body != "" {
			t.Errorf("%d %q", resp.StatusCode, body)
		}
		if resp, body = send(t, c, "HEAD", "/head", nil); resp.Header.Get("X-New") != "yes" || body != "" {
			t.Errorf("%q %v", body, resp.Header)
		}
		if _, body = send(t, c, "POST", "/api/after", strings.NewReader("{}")); !strings.Contains(body, "things") {
			t.Errorf("%q", body)
		}
		recs := l.records(t)
		if r := recs[0]; strings.Join(r.Rules, " ") != "js after" || r.Log != "asked with o https://example.com/api/x?q=1\n" {
			t.Errorf("%v %q", r.Rules, r.Log)
		}
		if r := recs[1]; len(r.Rules) != 0 || !strings.Contains(r.Note, "bad: line 2: ReferenceError") {
			t.Errorf("%v %q", r.Rules, r.Note)
		}
		if r := recs[2]; len(r.Rules) != 0 || r.Note != "" {
			t.Errorf("%v %q", r.Rules, r.Note)
		}
	})
}
