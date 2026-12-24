package control

import (
	"encoding/json"
	"testing"

	"tapira/internal/capture"
)

func TestStats(t *testing.T) {
	s, srv := newAPI(t)
	add(s, "GET", "https://a.test/1?q", "", "12", 200).End(nil)
	add(s, "GET", "https://a.test/2", "", "345", 500).End(nil)
	add(s, "GET", "https://b.test/", "", "", 200).End(nil)
	for q, want := range map[string][]capture.Stat{
		"by=host":                                {{Name: "a.test", Count: 2, Failed: 1, Received: 5}, {Name: "b.test", Count: 1}},
		"by=path&host=a.test":                    {{Name: "a.test", Path: "/1", Count: 1, Received: 2}, {Name: "a.test", Path: "/2", Count: 1, Failed: 1, Received: 3}},
		"by=app&only=error":                      {{Count: 1, Failed: 1, Received: 3}},
		"by=type&after=2&app=":                   {{Count: 1}},
		"by=host&host=other.test":                {},
		"by=host&" + where("contains", "b.test"): {{Name: "b.test", Count: 1}},
	} {
		b, _ := get(t, srv.URL+"/stats?"+q)
		var out capture.Stats
		if err := json.Unmarshal([]byte(b), &out); err != nil || out.Rows == nil {
			t.Fatal(q, err, b)
		}
		if len(out.Rows) != len(want) {
			t.Errorf("%s: %s", q, b)
			continue
		}
		for i, r := range out.Rows {
			if r.Timed != r.Count {
				t.Errorf("%s: %d of %d have a time", q, r.Timed, r.Count)
			}
			r.Timed, r.Median, r.P95, r.Time = 0, 0, 0, 0
			if r != want[i] {
				t.Errorf("%s: got %+v, want %+v", q, r, want[i])
			}
		}
	}
	for _, q := range []string{"", "by=", "by=nonsense", "by=host&after=x", "by=host&where=x", "by=host&" + where("matches", "(")} {
		if _, resp := get(t, srv.URL+"/stats?"+q); resp.StatusCode != 400 {
			t.Errorf("%q: %d", q, resp.StatusCode)
		}
	}
}
