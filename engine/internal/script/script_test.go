package script

import (
	"strings"
	"testing"
	"time"

	"github.com/dop251/goja"
)

func run(t *testing.T, src string, request Message, response *Message) (Message, string, error) {
	t.Helper()
	s, err := Compile(src)
	if err != nil {
		t.Fatal(err)
	}
	return s.Run(request, response, 1<<20)
}

func TestRequest(t *testing.T) {
	m, log, err := run(t, `
const count = (n) => n + 1;
function onRequest(request) {
  const data = JSON.parse(request.body);
  data.n = count(data.n);
  request.body = JSON.stringify(data);
  request.method = 'PUT';
  request.url = request.url.replace('/v1/', '/v2/');
  request.headers.set('x-a', '2');
  request.headers.append('X-B', 'é');
  request.headers.delete('COOKIE');
  console.log('n is', data.n, {a: [1]}, request.headers.get('X-A'), request.headers.get('none'), request.headers.getAll('x-a').length);
}`, Message{Method: "POST", URL: "https://a.test/v1/x", Header: "Host: a.test\r\nX-A: 1\r\nCookie: c\r\nX-A: 3\r\nX-C: d\r\n e\r\n", Body: []byte(`{"n": 1}`)}, nil)
	if err != nil {
		t.Fatal(err)
	}
	if m.Method != "PUT" || m.URL != "https://a.test/v2/x" || string(m.Body) != `{"n":2}` ||
		m.Header != "Host: a.test\r\nx-a: 2\r\nX-C: d\r\n e\r\nX-B: é\r\n" {
		t.Errorf("%+v %s", m, m.Body)
	}
	if log != "n is 2 {\"a\":[1]} 2 null 1\n" {
		t.Errorf("%q", log)
	}
}

func TestResponse(t *testing.T) {
	req := Message{Method: "GET", URL: "https://a.test/", Header: "X-A: 1\r\n"}
	m, _, err := run(t, `function onResponse(response, request) {
  response.status = 201;
  for (const [name, value] of response.headers.entries()) response.headers.set(name, value + request.headers.get('x-a'));
  response.body = request.method + ' ' + response.body;
}`, req, &Message{Status: 200, Header: "X-R: r\r\n", Body: []byte("ü")})
	if err != nil || m.Status != 201 || m.Header != "X-R: r1\r\n" || string(m.Body) != "GET ü" {
		t.Errorf("%v %+v", err, m)
	}
	m, _, err = run(t, `async function onResponse(r) { r.body = new Uint8Array([0, 255]); await null; r.status = 202 }`, req, &Message{Status: 200})
	if err != nil || string(m.Body) != "\x00\xff" || m.Status != 202 {
		t.Errorf("%v %+v", err, m)
	}
}

func TestMistakes(t *testing.T) {
	for src, want := range map[string]string{
		"function onRequest( {":                               "line 1",
		"function other() {}":                                 "neither",
		"\nthrow new Error('no')":                             "line 2: Error: no",
		"onRequest = 1":                                       "neither",
		"function onRequest() {}\nrequire('fs')":              "require is not defined",
		"function onRequest() {}\nsetTimeout(onRequest, 100)": "setTimeout is not defined",
	} {
		if _, err := Compile(src); err == nil || !strings.Contains(err.Error(), want) {
			t.Errorf("%q: %v", src, err)
		}
	}
	// A file that a source map names must not be read.
	if _, err := Compile("function onRequest() {}\n//# sourceMappingURL=/nonexistent.map"); err != nil {
		t.Error(err)
	}
	for body, want := range map[string]string{
		"\n r.nothing.x = 1":                    "line 2: TypeError",
		"r.body = {}":                           "JSON.stringify",
		"r.body = 'x'.repeat(2 << 20)":          "too large",
		"r.headers.set('A', 'b\\r\\nC: d')":     "not a header",
		"r.headers = {}":                        "cannot be changed",
		"r.body.length":                         "not UTF-8",
		"q.url = ''":                            "already been sent",
		"q.headers.delete('A')":                 "already been sent",
		"(function f() { f() })()":              "",
		"[1].map(function f() { [1].map(f) })":  "",
		"return new Promise(() => {})":          "will not come",
		"return Promise.reject(new Error('p'))": "Error: p",
		"JSON.parse('['.repeat(1000000))":       "SyntaxError",
	} {
		_, _, err := run(t, "function onResponse(r, q) {"+body+"}", Message{}, &Message{Body: []byte("\xff")})
		if err == nil || !strings.Contains(err.Error(), want) {
			t.Errorf("%s: %v", body, err)
		}
	}
	_, log, err := run(t, "function onRequest() { console.log('x'.repeat(9000)); console.log('y'); throw 'end' }", Message{}, nil)
	if err == nil || len(log) > maxLog+10 || !strings.HasPrefix(log, "xxx") {
		t.Errorf("%d %v", len(log), err)
	}
}

func TestGivesUp(t *testing.T) {
	defer func(d time.Duration, h uint64) { maxTime, maxHeap = d, h }(maxTime, maxHeap)
	maxTime, maxHeap = 300*time.Millisecond, 64<<20
	for body, want := range map[string]error{
		"for (;;) {}":                           errSlow,
		"try { for (;;) {} } finally { }":       errSlow,
		"const a = []; for (;;) a.push([1, 2])": errHeap,
	} {
		if want == errHeap {
			maxTime = 20 * time.Second
		} else {
			maxTime = 300 * time.Millisecond
		}
		start := time.Now()
		_, _, err := run(t, "function onRequest() {"+body+"}", Message{}, nil)
		if err != want {
			t.Errorf("%s: %v", body, err)
		}
		if d := time.Since(start); want == errSlow && d > 3*time.Second {
			t.Errorf("%s: took %v", body, d)
		}
	}
}

// Some things cannot be interrupted, for example a regular expression.
func TestStuck(t *testing.T) {
	defer func(d time.Duration) { maxTime = d }(maxTime)
	maxTime = 50 * time.Millisecond
	end := make(chan struct{})
	block := func(*goja.Runtime) (int, error) { <-end; return 0, nil }
	for i := range cap(slots) {
		if _, err := guard(block); err != errSlow || int(stuck.Load()) != i+1 {
			t.Fatalf("%v, %d are stuck", err, stuck.Load())
		}
		maxTime = 5 * time.Second
		if i+1 < cap(slots) { // the others can still run
			if _, err := guard(func(*goja.Runtime) (int, error) { return 0, nil }); err != nil {
				t.Fatal(err)
			}
		}
		maxTime = 50 * time.Millisecond
	}
	maxTime = time.Minute
	if _, err := guard(block); err != errBusy { // at once
		t.Error(err)
	}
	close(end)
	for deadline := time.Now().Add(10 * time.Second); stuck.Load() > 0 || len(slots) > 0; time.Sleep(time.Millisecond) {
		if time.Now().After(deadline) {
			t.Fatal("still stuck")
		}
	}
}

func BenchmarkRun(b *testing.B) {
	s, err := Compile("function onRequest(r) { r.headers.set('A', 'b') }")
	if err != nil {
		b.Fatal(err)
	}
	for b.Loop() {
		if _, _, err := s.Run(Message{Header: "Host: a\r\n"}, nil, 1<<20); err != nil {
			b.Fatal(err)
		}
	}
}
