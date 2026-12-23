package capture

import (
	"bytes"
	"compress/gzip"
	"context"
	"strings"
	"testing"
)

func TestOperationsIn(t *testing.T) {
	for body, want := range map[string]string{
		`{"query":"query GetUser($id: ID!) { user(id: $id) { name } }","variables":{"id":1}}`:            "query GetUser",
		`{"query":"mutation Login { login }"}`:                                                           "mutation Login",
		`{"query":"\n# mutation No {\n  subscription  OnMessage @live(if: true) { message }"}`:           "subscription OnMessage",
		`{"query":"{ me { id } posts(first: 3, by: {name: \"}\"}) { id } }"}`:                            "query { me posts }",
		`{"query":"{ first: user(id: 1) @skip(if: $no) { id } ...Rest ... on Query { b } last }"}`:       "query { user last }",
		`{"query":"query ($a: In = {b: 1}) { search }"}`:                                                 "query { search }",
		`{"query":"fragment F on User { id } query A { a } mutation B { b }"}`:                           "query A",
		`{"query":"fragment F on User { id } query A { a } mutation B { b }","operationName":"B"}`:       "mutation B",
		`{"operationName":"Feed","variables":{"q":[{"query":"no"}]},"extensions":{"persistedQuery":{}}}`: "Feed",
		`[{"query":"query A { a }"},{"query":"mutation B { b }"},{"query":"query A { a }"}]`:             "query A, mutation B",
		`{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"method":"no"}}`:                        "tools/call",
		`[{"jsonrpc":"2.0","method":"a"},{"jsonrpc":"2.0","method":"b"}]`:                                "a, b",
		// cut off
		`{"operationName":"Long","query":"query Long { a`: "Long",
		// something else
		`{"query":"query cats"}`:            "",
		`{"query":"cats and dogs"}`:         "",
		`{"query":{"match":{"title":"x"}}}`: "",
		`{"query":"{"}`:                     "",
		`{"operationName":"x"}`:             "",
		`{"method":"GET"}`:                  "",
		`["a"]`:                             "",
		`{`:                                 "",
	} {
		if got := operationsIn([]byte(body)); got != want {
			t.Errorf("%s: %q, want %q", body, got, want)
		}
	}
}

func FuzzOperation(f *testing.F) {
	f.Add(`{"query":"query A($a: B = {c: \"\"\"d\"\"\"}) @e { f: g ... on H { i } }"}`)
	f.Add("query \"\\")
	f.Fuzz(func(_ *testing.T, s string) {
		operationsIn([]byte(s))
		graphQL(s, "")
		operationInURL("http://a.test/?" + s)
	})
}

func TestOperation(t *testing.T) {
	s, err := Open(t.TempDir(), DefaultLimits)
	if err != nil {
		t.Fatal(err)
	}
	var zipped bytes.Buffer
	z := gzip.NewWriter(&zipped)
	z.Write([]byte(`{"query":"mutation Zipped { a }"}`))
	z.Close()
	send := func(method, url, header string, body ...string) {
		tx := s.Begin("http", "", method, url)
		tx.Edit(func(r *Record) { r.ReqHeader = method + " / HTTP/1.1\r\n" + header + "\r\n\r\n" })
		for _, piece := range body {
			tx.ReqBody().Write([]byte(piece))
		}
		tx.End(nil)
	}
	const u = "https://a.test/graphql"
	send("POST", u, "Content-Type: application/json", `{"variables":{}`, `,"query":"mutation Login { a }"}`)
	send("POST", u, "Content-Type: application/json\r\nContent-Encoding: gzip", zipped.String())
	send("POST", u, "Content-Type: application/graphql", "query Plain { a }")
	send("GET", u+"?query=query+Get+%7B+a+%7D", "Accept: */*")
	send("GET", u+"?operationName=Known&variables=%7B%7D", "Accept: */*")
	send("GET", "https://a.test/search?query=cats", "Accept: */*")
	send("POST", u, "Content-Type: application/json",
		`{"operationName":"Big","variables":{"a":"`+strings.Repeat("a", 100<<10), `"},"query":"query Big { a }"}`)
	if _, err := s.Import(context.Background(), Record{Kind: "http", Method: "POST", URL: u,
		ReqHeader: "POST / HTTP/1.1\r\nContent-Encoding: gzip\r\n\r\n"}, []byte(`{"query":"query File { a }"}`), nil); err != nil {
		t.Fatal(err)
	}
	if err := s.Close(); err != nil {
		t.Fatal(err)
	}
	check := func(s *Store) {
		t.Helper()
		page, _ := s.List(Filter{}, 0, 20)
		var got []string
		for _, r := range page {
			got = append(got, r.Op)
		}
		want := "mutation Login|mutation Zipped|query Plain|query Get|Known||Big|query File"
		if s := strings.Join(got, "|"); s != want {
			t.Errorf("got  %s\nwant %s", s, want)
		}
		for q, want := range map[string]string{
			"operation is login":          "1",
			"operation is mutation login": "1",
			"operation starts mutation":   "1 2",
			"summary contains zipped":     "2",
			"^operation is Known":         "5",
			"!operation matches .":        "6",
		} {
			if got := find(t, s, q); got != want {
				t.Errorf("%s: %q, want %q", q, got, want)
			}
		}
	}
	check(s)
	again, err := Reopen(s.Dir, DefaultLimits)
	if err != nil {
		t.Fatal(err)
	}
	defer again.Close()
	check(again)
}

func BenchmarkOperation(b *testing.B) {
	body := []byte(`{"operationName":"A","variables":{"a":"` + strings.Repeat("a", 50<<10) + `"},"query":"query A { a }"}`)
	b.SetBytes(int64(len(body)))
	for b.Loop() {
		operationsIn(body)
	}
}
