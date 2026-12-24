package rules

import (
	"path/filepath"
	"slices"
	"testing"
)

// full makes a path that also has a drive on Windows.
func full(name string) string {
	p, _ := filepath.Abs("/" + name)
	return p
}

func TestMatch(t *testing.T) {
	const url = "https://api.test/v1/users?page=2"
	for p, want := range map[string]bool{
		"https://api.test/v1/users":        true, // whatever the parameters
		"https://api.test/v1/users?page=2": true,
		"https://api.test/v1/users?page=3": false,
		"api.test/v1/users":                true,
		"https://api.test/*":               true,
		"*/users":                          true,
		"*page=2":                          true,
		"*.test/*/users*":                  true,
		"http://api.test/*":                false,
		"https://api.test/v1":              false,
		"*":                                true,
		"*users*users":                     false,
		"https://API.test/v1/users":        true,
		"API.test/v1/users":                true,
		"https://api.test:443/v1/users":    true,
		"api.test:443/v1/users":            true,
		"api.test:80/v1/users":             false,
		"https://api.test/V1/users":        false,
		"HTTPS://Api.*":                    true,
	} {
		s := new(Set)
		if err := s.Replace([]Rule{{Name: "x", On: true, Kind: Header, Op: "remove", Field: "a", URL: p}}); err != nil {
			t.Fatal(err)
		}
		if got := len(s.Match("GET", url).Req) == 1; got != want {
			t.Errorf("%s: %v", p, got)
		}
		if got := len(s.Match("GET", "https://API.test:443/v1/users?page=2").Req) == 1; got != want {
			t.Errorf("%s with a port: %v", p, got)
		}
	}
}

func TestOrderAndMethod(t *testing.T) {
	s := new(Set)
	err := s.Replace([]Rule{
		{Name: "off", Kind: MapLocal, URL: "*", File: full("a")},
		{Name: "post", On: true, Kind: MapLocal, URL: "*", Method: "POST", File: full("b")},
		{Name: "first", On: true, Kind: MapLocal, URL: "*", File: full("c")},
		{Name: "second", On: true, Kind: MapLocal, URL: "*", File: full("d")},
		{Name: "head", On: true, Kind: Header, URL: "*", Op: "set", Field: "X-A", Value: "1", Response: true},
	})
	if err != nil {
		t.Fatal(err)
	}
	h := s.Match("GET", "http://a.test/")
	if h.Local == nil || h.Local.File != full("c") || !slices.Equal(h.RuleNames, []string{"first", "head"}) || len(h.Resp) != 1 {
		t.Errorf("%+v", h)
	}
}

func TestRefuses(t *testing.T) {
	for _, r := range []Rule{
		{Kind: Header, URL: "*", Op: "set", Field: "Content-Length", Value: "1"},
		{Kind: Header, URL: "*", Op: "set", Field: "transfer-encoding", Value: "x"},
		{Kind: Header, URL: "*", Op: "remove", Field: "Host"},
		{Kind: Header, URL: "*", Op: "set", Field: "X", Value: "a\r\nY: b"},
		{Kind: Header, URL: "*", Op: "set", Field: "X Y", Value: "a"},
		{Kind: Header, URL: "", Op: "set", Field: "X", Value: "a"},
		{Kind: MapLocal, URL: "*", File: "relative"},
		{Kind: MapLocal, URL: "*", File: full("a"), Status: 304},
		{Kind: "other", URL: "*"},
		{Kind: MapRemote, URL: "*"},
		{Kind: MapRemote, URL: "*", To: "ftp://a.test"},
		{Kind: MapRemote, URL: "*", To: "https:///path"},
		{Kind: MapRemote, URL: "*", To: "https://me:pw@a.test"},
		{Kind: MapRemote, URL: "a.test/x", To: "b.test/*"},
		{Kind: Block, URL: "*", Status: 101},
		{Kind: Slow, URL: "*", Delay: -1},
		{Kind: Slow, URL: "*", Delay: 1e9},
		{Kind: Slow, URL: "*", Rate: -1},
		{Kind: Script, URL: "*"},
		{Kind: Script, URL: "*", Script: "function onRequest( {}"},
	} {
		if new(Set).Replace([]Rule{r}) == nil {
			t.Errorf("accepted %+v", r)
		}
	}
}

func TestKept(t *testing.T) {
	dir := t.TempDir()
	s, err := Load(dir)
	if err != nil {
		t.Fatal(err)
	}
	if err := s.Replace([]Rule{{Name: "a", On: true, Kind: MapLocal, URL: "*", File: full("a")}}); err != nil {
		t.Fatal(err)
	}
	if s, err = Load(dir); err != nil || len(s.All()) != 1 || s.All()[0].Name != "a" {
		t.Fatal(err, s)
	}
	if !s.MayAnswer("anything") {
		t.Error("a pattern for every address may map any host")
	}
}

func TestMatchOddAddresses(t *testing.T) {
	for _, c := range [][2]string{
		{"https://api.test", "https://api.test/"},
		{"api.test", "http://api.test/?a=1"},
		{"api.test/login?next=https://x.test/", "https://api.test/login?next=https://x.test/"},
	} {
		s := new(Set)
		if err := s.Replace([]Rule{{On: true, Kind: MapLocal, File: full("x"), URL: c[0]}}); err != nil {
			t.Fatal(err)
		}
		if s.Match("GET", c[1]).Local == nil || !s.MayAnswer("api.test") {
			t.Errorf("%s does not cover %s", c[0], c[1])
		}
	}
}

func TestMapRemote(t *testing.T) {
	for _, c := range []struct{ url, to, in, want string }{
		{"api.test/*", "http://localhost:3000", "https://api.test/v1/a?b=c", "http://localhost:3000/v1/a?b=c"},
		{"api.test/*", "http://localhost:3000/", "https://api.test/v1/a?b=c", "http://localhost:3000/?b=c"},
		{"api.test/v1/*", "localhost/mock/*", "https://api.test/v1/a/b?c", "https://localhost/mock/a/b?c"},
		{"api.test/v1/*", "localhost/*", "https://api.test/v1/", "https://localhost/"},
		{"*/v1/*", "http://localhost/v2/*", "https://api.test/x/v1/a", "http://localhost/v2/a"},
		{"*", "http://localhost/*", "https://api.test/x/y", "http://localhost/x/y"},
		{"*", "wss://localhost", "https://api.test", "https://localhost/"},
		{"api.test/a", "b.test/b?fixed=1", "https://api.test/a?c=d", "https://b.test/b?fixed=1"},
		{"api.test/a", "http://[::1]:80/b", "https://api.test/a", "http://[::1]:80/b"},
	} {
		var s Set
		if err := s.Replace([]Rule{{On: true, Kind: MapRemote, URL: c.url, To: c.to}}); err != nil {
			t.Errorf("%s: %v", c.to, err)
			continue
		}
		if got := s.Match("GET", c.in).To; got != c.want {
			t.Errorf("%s -> %s: %s became %s, want %s", c.url, c.to, c.in, got, c.want)
		}
	}
}

func TestOneRuleDecides(t *testing.T) {
	var s Set
	err := s.Replace([]Rule{
		{On: true, Kind: Slow, URL: "*", Delay: 1}, {On: true, Kind: Slow, URL: "*", Delay: 2},
		{Kind: MapLocal, URL: "*", File: full("off")},
		{On: true, Kind: Block, URL: "*/b"}, {On: true, Kind: MapRemote, URL: "*", To: "c.test"}, {On: true, Kind: MapLocal, URL: "*", File: full("f")},
		{On: true, Kind: NoCache, URL: "*"},
	})
	if err != nil {
		t.Fatal(err)
	}
	h := s.Match("GET", "https://a.test/b")
	if h.Block == nil || h.To != "" || h.Local != nil || h.Slow.Delay != 1 || len(h.RuleNames) != 3 || len(h.Req) != 4 || len(h.Resp) != 4 {
		t.Errorf("%+v", h)
	}
	if h := s.Match("GET", "https://a.test/a"); h.Block != nil || h.To != "https://c.test/a" || h.Local != nil {
		t.Errorf("%+v", h)
	}
}
