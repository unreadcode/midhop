package capture

import (
	"cmp"
	"math"
	"slices"
	"strings"
)

// Stat sums up some records. Sizes are those of the bodies.
type Stat struct {
	Name     string `json:"name"`           // the host, program or media type; "" if there is none
	Path     string `json:"path,omitempty"` // below the host, only if that was asked for
	Count    int    `json:"count"`
	Failed   int    `json:"failed"` // as the kind "error" of a filter
	Received int64  `json:"received"`
	Sent     int64  `json:"sent"`

	// Timed is how many the durations are about. Those of open requests are
	// not known yet, and those of WebSockets, event streams and tunnels tell
	// how long somebody listened.
	Timed  int   `json:"timed"`
	Median int64 `json:"median_us"`
	P95    int64 `json:"p95_us"`
	Time   int64 `json:"time_us"` // all of them together
}

// Stats are the figures of all matching records, and of each group of them.
type Stats struct {
	Total Stat   `json:"total"`
	Rows  []Stat `json:"rows"`           // the largest groups first
	Rest  int    `json:"rest,omitempty"` // how many groups were left out
	// Searching tells that more may turn up, as in Page.
	Searching bool `json:"searching"`
}

// maxStats limits the groups, because a path may hold an ID of its own for
// every request.
const maxStats = 500

type statKey struct{ name, path string }

// statKeys are the ways to group records.
var statKeys = map[string]func(*Summary) statKey{
	"host": func(s *Summary) statKey { return statKey{name: hostOf(s.URL)} },
	"path": func(s *Summary) statKey { return statKey{hostOf(s.URL), steps(s.URL)} },
	"app":  func(s *Summary) statKey { return statKey{name: s.App} },
	"type": func(s *Summary) statKey { return statKey{name: s.Type} },
}

// timed reports whether the duration tells how fast the answer was.
func (s *Summary) timed() bool {
	return s.Done && s.Kind == "http" && s.Type != "text/event-stream"
}

type tally struct {
	Stat
	times []int64
}

func (t *tally) add(s *Summary) {
	t.Count++
	if s.failed() {
		t.Failed++
	}
	t.Received += s.RespSize
	t.Sent += s.ReqSize
	if s.timed() {
		t.Time += s.Duration
		t.times = append(t.times, s.Duration)
	}
}

func (t *tally) stat() Stat {
	slices.Sort(t.times)
	t.Timed, t.Median, t.P95 = len(t.times), median(t.times), percentile(t.times, .95)
	return t.Stat
}

// median takes sorted numbers. Between two in the middle, it is their mean.
func median(sorted []int64) int64 {
	n := len(sorted)
	if n == 0 {
		return 0
	}
	low, high := sorted[(n-1)/2], sorted[n/2]
	return low + (high-low)/2
}

// percentile returns the least of the sorted numbers that the given part of
// them does not exceed. It is always one of them, so with few it is the
// largest.
func percentile(sorted []int64, part float64) int64 {
	if len(sorted) == 0 {
		return 0
	}
	return sorted[max(int(math.Ceil(part*float64(len(sorted)))), 1)-1]
}

// Stats sums up the matching records by "host", "path", "app" or "type". It
// returns false for anything else. Like the other queries, it reads only what
// is in memory and holds no lock that the traffic waits for.
func (s *Store) Stats(f Filter, by string) (out Stats, ok bool) {
	key := statKeys[by]
	if key == nil {
		return out, false
	}
	var total tally
	groups := map[statKey]*tally{}
	out.Searching = s.chosen(f, func(sum *Summary, _ bool) {
		total.add(sum)
		k := key(sum)
		g := groups[k]
		if g == nil {
			g = &tally{Stat: Stat{Name: k.name, Path: k.path}}
			groups[k] = g
		}
		g.add(sum)
	})
	all := make([]*tally, 0, len(groups))
	for _, g := range groups {
		all = append(all, g)
	}
	slices.SortFunc(all, func(a, b *tally) int {
		return cmp.Or(cmp.Compare(b.Count, a.Count), strings.Compare(a.Name, b.Name), strings.Compare(a.Path, b.Path))
	})
	n := min(len(all), maxStats)
	out.Rest = len(all) - n
	out.Rows = make([]Stat, n)
	for i, g := range all[:n] {
		out.Rows[i] = g.stat()
	}
	out.Total = total.stat()
	return out, true
}
