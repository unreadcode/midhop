package capture

import (
	"fmt"
	"reflect"
	"strings"
	"testing"
)

func TestLevels(t *testing.T) {
	s, err := Open(t.TempDir(), DefaultLimits)
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	for _, u := range []string{
		"https://a.test", "https://a.test/", "https://a.test/v1/items?next=/x/y", "https://a.test/v1/items/10",
		"https://a.test/v1/items/9/", "https://a.test/v1/items/9/parts#z", "https://a.test/v10", "https://a.test/v1//odd",
		"https://a.test:8443/v1", "https://b.test/v1/items", "https://a.test:443/v1/%2Fq",
	} {
		s.Begin("http", "c", "GET", u).End(nil)
	}
	tell := func(l Level) string {
		var out []string
		for _, p := range l.Paths {
			more := ""
			if p.More {
				more = "+"
			}
			out = append(out, fmt.Sprintf("%s%s:%d", p.Name, more, p.Count))
		}
		return strings.Join(out, " ")
	}
	g := s.Groups(Filter{Host: "b.test", App: "x"}, "a.test", "a.test/v1", "a.test/v1", "a.test/v1/items", "a.test/none", "c.test")
	want := map[string]string{
		"a.test":          "v1+:6 v10:1",
		"a.test/v1":       "%2Fq:1 items+:4",
		"a.test/v1/items": "9+:2 10:1",
		"a.test/none":     "",
		"c.test":          "",
	}
	got := map[string]string{}
	for at, l := range g.Levels {
		got[at] = tell(l)
	}
	if !reflect.DeepEqual(got, want) {
		t.Errorf("got %v", got)
	}
	// A count tells what choosing the entry shows.
	for path, n := range map[string]int{"": 9, "/v1": 6, "/v1/items": 4, "/v1/items/9": 2, "/v10": 1, "/v": 0} {
		if _, total := s.List(Filter{Host: "a.test", Path: path}, 0, 1); total != n {
			t.Errorf("%q shows %d, not %d", path, total, n)
		}
	}
	for i := range maxLevel + 20 {
		s.Begin("http", "c", "GET", fmt.Sprintf("https://many.test/%d", i)).End(nil)
	}
	if l := s.Groups(Filter{}, "many.test").Levels["many.test"]; len(l.Paths) != maxLevel || l.Rest != 20 || l.Paths[10].Name != "10" {
		t.Errorf("%d and %d", len(l.Paths), l.Rest)
	}
}
