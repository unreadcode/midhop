package capture

import (
	"bytes"
	"compress/gzip"
	"fmt"
	"strings"
	"testing"
)

func TestFaultIn(t *testing.T) {
	for body, want := range map[string]string{
		`{"errors":[{"message":"no such user","path":["user"],"extensions":{"code":"NOT_FOUND"}}],"data":{"user":null}}`: "GraphQL 1 no such user|user|NOT_FOUND",
		`{"data":null,"errors":[{"message":"a"},{"message":"b"}]}`:                                                       "GraphQL 2 a||; b||",
		`{"data":{"me":{"id":1},"posts":null},"errors":[{"message":"a","path":["posts",0,"a b"]}]}`:                      `GraphQL partly 1 a|posts[0]["a b"]|`,
		`{"errors":["text",{"message":7,"extensions":[],"path":"x"}]}`:                                                   "GraphQL 2 text||; 7||",
		`[{"data":{"a":1}},{"errors":[{"message":"a"}]}]`:                                                                "GraphQL partly 1 a||",
		`{"error":{"code":-32601,"message":"no such method"},"id":1,"jsonrpc":"2.0"}`:                                    "JSON-RPC 1 no such method||-32601",
		`[{"jsonrpc":"2.0","result":0},{"jsonrpc":"2.0","error":{"code":1,"message":"a"}}]`:                              "JSON-RPC partly 1 a||1",
		// cut off after what matters
		`{"errors":[{"message":"a"}],"data":{"us`: "GraphQL 1 a||",
		// nothing wrong
		`{"data":{"errors":[{"message":"a"}]},"errors":[]}`:    "",
		`{"data":{"a":1},"errors":null}`:                       "",
		`{"jsonrpc":"2.0","result":{"error":{}},"error":null}`: "",
		`{"error":{"message":"not JSON-RPC"}}`:                 "",
		`<html>`:                                               "", ``: "", `[`: "", `[1]`: "", `"errors"`: "",
	} {
		got := ""
		if f := faultIn(strings.NewReader(body)); f != nil {
			var es []string
			for _, e := range f.Errors {
				es = append(es, e.Message+"|"+e.Path+"|"+e.Code)
			}
			partly := ""
			if f.Partial {
				partly = "partly "
			}
			got = fmt.Sprintf("%s %s%d %s", f.Kind, partly, f.Count, strings.Join(es, "; "))
		}
		if got != want {
			t.Errorf("%s\ngot  %q\nwant %q", body, got, want)
		}
	}
	f := faultIn(strings.NewReader(`{"errors":[` + strings.Repeat(`{"message":"`+strings.Repeat("ä", 1000)+`"},`, 20) + `{}]}`))
	if f.Count != 21 || len(f.Errors) != maxFaults || len(f.Errors[0].Message) > faultText+3 {
		t.Errorf("%d %d", f.Count, len(f.Errors))
	}
}

func FuzzFault(f *testing.F) {
	f.Add(`{"errors":[{"message":"a","path":["b",1]}],"data":{"c":[{}]},"error":{},"jsonrpc":"2.0"}`)
	f.Fuzz(func(_ *testing.T, s string) { faultIn(strings.NewReader(s)) })
}

func TestFault(t *testing.T) {
	s, err := Open(t.TempDir(), DefaultLimits)
	if err != nil {
		t.Fatal(err)
	}
	send := func(ask, header string, answer ...string) {
		tx := s.Begin("http", "", "POST", "https://a.test/graphql")
		tx.Edit(func(r *Record) {
			r.ReqHeader = "POST / HTTP/1.1\r\nContent-Type: application/json\r\n\r\n"
			r.Status, r.RespHeader = 200, "HTTP/1.1 200 OK\r\n"+header+"\r\n\r\n"
		})
		tx.ReqBody().Write([]byte(ask))
		for _, piece := range answer {
			tx.RespBody().Write([]byte(piece))
		}
		tx.End(nil)
	}
	const ask, bad = `{"query":"query A { a }"}`, `{"errors":[{"message":"no"}],"data":null}`
	var zipped bytes.Buffer
	z := gzip.NewWriter(&zipped)
	z.Write([]byte(bad))
	z.Close()
	send(ask, "X: 1", bad[:20], bad[20:])
	send(ask, "Content-Encoding: gzip", zipped.String())
	send(ask, "Content-Encoding: unknown", bad)
	send(ask, "X: 1", `{"data":{"a":1}}`)
	send(`{"name":"x"}`, "X: 1", bad) // some other API
	send(ask, "X: 1", `{"data":{"b":1,"a":null},"errors":[{"message":"no a"}]}`)
	if err := s.Close(); err != nil {
		t.Fatal(err)
	}
	check := func(s *Store) {
		t.Helper()
		if got := find(t, s, "state is error"); got != "1 2 6" {
			t.Errorf("%q", got)
		}
		page, _ := s.List(Filter{}, 0, 20)
		if a, b := page[0], page[5]; a.Fault != "failed" || a.FaultText != "no" || b.Fault != "partial" || page[3].Fault != "" {
			t.Errorf("%+v %+v", a, b)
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

func BenchmarkFault(b *testing.B) {
	body := `{"data":{"list":[` + strings.Repeat(`{"id":1,"name":"some name","tags":["a","b"]},`, 90000) + `{}]}}`
	b.SetBytes(int64(len(body)))
	for b.Loop() {
		faultIn(strings.NewReader(body))
	}
}
