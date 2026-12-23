package capture

import (
	"cmp"
	"slices"
	"strings"
)

// PathCount is one step of a path below a host or below another step.
type PathCount struct {
	Name  string `json:"name"`
	Count int    `json:"count"`
	More  bool   `json:"more,omitempty"` // there are steps below it
}

// Level is what is directly below a host or a path.
type Level struct {
	Paths []PathCount `json:"paths"`
	Rest  int         `json:"rest,omitempty"` // how many were left out
}

// maxLevel limits a level, because a path may hold an ID of its own for every
// request.
const maxLevel = 500

// steps returns the path of an address without the query and without a "/" at
// its end.
func steps(url string) string {
	p := pathOf(url)
	if i := strings.IndexAny(p, "?#"); i >= 0 {
		p = p[:i]
	}
	return strings.TrimRight(p, "/")
}

// below returns what follows path in steps, or false if that is elsewhere.
// "/a" holds "/a" and "/a/b", but not "/ab".
func below(steps, path string) (string, bool) {
	rest, ok := strings.CutPrefix(steps, path)
	return rest, ok && (rest == "" || rest[0] == '/')
}

func (f *Filter) holds(sum *Summary, host string) bool {
	if f.Host != "" && f.Host != host || f.App != "" && f.App != sum.App {
		return false
	}
	if f.Path == "" {
		return true
	}
	_, ok := below(steps(sum.URL), f.Path)
	return ok
}

// tree counts the levels that are open, each named by its host and path.
type tree map[string][]*openLevel

type openLevel struct {
	path  string
	steps map[string]*PathCount
}

func newTree(open []string) tree {
	t := tree{}
	for _, at := range open {
		host, path := at, ""
		if i := strings.IndexByte(at, '/'); i >= 0 {
			host, path = at[:i], at[i:]
		}
		if !slices.ContainsFunc(t[host], func(l *openLevel) bool { return l.path == path }) {
			t[host] = append(t[host], &openLevel{path, map[string]*PathCount{}})
		}
	}
	return t
}

func (t tree) add(host, steps string) {
	for _, l := range t[host] {
		rest, ok := below(steps, l.path)
		if !ok || rest == "" {
			continue
		}
		name, more, _ := strings.Cut(rest[1:], "/")
		if name == "" {
			continue // "//" is not worth a level
		}
		c := l.steps[name]
		if c == nil {
			c = &PathCount{Name: name}
			l.steps[name] = c
		}
		c.Count++
		c.More = c.More || more != "" && more[0] != '/'
	}
}

func (t tree) levels() map[string]Level {
	out := map[string]Level{}
	for host, list := range t {
		for _, l := range list {
			all := make([]PathCount, 0, len(l.steps))
			for _, c := range l.steps {
				all = append(all, *c)
			}
			slices.SortFunc(all, func(a, b PathCount) int { return byNumber(a.Name, b.Name) })
			n := min(len(all), maxLevel)
			out[host+l.path] = Level{Paths: all[:n], Rest: len(all) - n}
		}
	}
	return out
}

// byNumber puts 9 before 10, and numbers before words.
func byNumber(a, b string) int {
	digits := func(s string) bool { return strings.Trim(s, "0123456789") == "" }
	switch x, y := digits(a), digits(b); {
	case x && y:
		p, q := strings.TrimLeft(a, "0"), strings.TrimLeft(b, "0")
		return cmp.Or(cmp.Compare(len(p), len(q)), strings.Compare(p, q), strings.Compare(a, b))
	case x:
		return -1
	case y:
		return 1
	}
	return strings.Compare(a, b)
}
