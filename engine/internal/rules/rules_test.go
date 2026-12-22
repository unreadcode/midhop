package rules

import (
	"slices"
	"testing"
)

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
		{Name: "off", Kind: MapLocal, URL: "*", File: "/a"},
		{Name: "post", On: true, Kind: MapLocal, URL: "*", Method: "POST", File: "/b"},
		{Name: "first", On: true, Kind: MapLocal, URL: "*", File: "/c"},
		{Name: "second", On: true, Kind: MapLocal, URL: "*", File: "/d"},
		{Name: "head", On: true, Kind: Header, URL: "*", Op: "set", Field: "X-A", Value: "1", Response: true},
	})
	if err != nil {
		t.Fatal(err)
	}
	h := s.Match("GET", "http://a.test/")
	if h.Local == nil || h.Local.File != "/c" || !slices.Equal(h.RuleNames, []string{"first", "head"}) || len(h.Resp) != 1 {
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
		{Kind: MapLocal, URL: "*", File: "/a", Status: 304},
		{Kind: "other", URL: "*"},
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
	if err := s.Replace([]Rule{{Name: "a", On: true, Kind: MapLocal, URL: "*", File: "/a"}}); err != nil {
		t.Fatal(err)
	}
	if s, err = Load(dir); err != nil || len(s.All()) != 1 || s.All()[0].Name != "a" {
		t.Fatal(err, s)
	}
	if !s.MayMap("anything") {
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
		if err := s.Replace([]Rule{{On: true, Kind: MapLocal, File: "/x", URL: c[0]}}); err != nil {
			t.Fatal(err)
		}
		if s.Match("GET", c[1]).Local == nil || !s.MayMap("api.test") {
			t.Errorf("%s does not cover %s", c[0], c[1])
		}
	}
}
