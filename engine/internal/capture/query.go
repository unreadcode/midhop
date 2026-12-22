package capture

import (
	"math"
	"strconv"
	"strings"
	"time"
	"unicode"
)

// Term is one condition of a query.
type Term struct {
	not    bool
	holds  func(sum *Summary, marked bool) bool
	needle needle // looks at the content instead, if set
}

// Parse reads what the user typed: words separated by spaces, all of which
// must hold.
//
//	word               in the method, the address or the status
//	"two words"        the same, with a space
//	-word              must not hold; works with everything below
//	host: path: url: type: app: proto:
//	                   contain a text; with "=" in front it must be equal
//	method:post        is equal
//	status:404 status:4xx status:400-499 status:>=400
//	size:>10k time:>1s (or 500ms; plain numbers are bytes and milliseconds)
//	is:marked is:changed is:error is:running
//	header:text        in the header fields of either side
//	body:text          in the content of either side
//
// Commas separate alternatives, except in header: and body:. What is not
// understood is searched for as it stands, so that addresses need no quotes.
func Parse(query string) (terms []Term) {
	for _, w := range words(query) {
		if t, ok := parse(w); ok {
			terms = append(terms, t)
		}
	}
	return terms
}

type word struct {
	text   string
	quoted bool // starts with a quote, so it is plain text
}

func words(s string) (out []word) {
	var b strings.Builder
	var in, started, quoted bool
	end := func() {
		if started && b.Len() > 0 {
			out = append(out, word{b.String(), quoted})
		}
		b.Reset()
		started, quoted = false, false
	}
	for _, r := range s {
		switch {
		case r == '"':
			if !started {
				quoted = true
			}
			in, started = !in, true
		case unicode.IsSpace(r) && !in:
			end()
		default:
			b.WriteRune(r)
			started = true
		}
	}
	end()
	return out
}

// parse returns false for a condition that is not complete yet, such as
// "status:", because the list is filtered while the user types.
func parse(w word) (t Term, ok bool) {
	text := w.text
	if w.quoted {
		return Term{holds: anywhere(text)}, true
	}
	if rest, not := strings.CutPrefix(text, "-"); not {
		if rest == "" {
			return t, false
		}
		text, t.not = rest, true
	}
	name, value, field := strings.Cut(text, ":")
	name = strings.ToLower(name)
	if field {
		switch name {
		case "header", "body":
			t.needle = needle{name == "body", lowerASCII(value)}
			return t, value != ""
		case "host", "path", "url", "type", "app", "proto", "method", "status", "size", "time", "is":
			if strings.Trim(value, "<>=,") == "" {
				return t, false
			}
			any := make([]func(*Summary, bool) bool, 0, 1)
			for v := range strings.SplitSeq(value, ",") {
				if strings.Trim(v, "<>=") == "" {
					continue
				}
				f := condition(name, v)
				if f == nil {
					any = nil
					break
				}
				any = append(any, f)
			}
			if len(any) > 0 {
				t.holds = func(s *Summary, marked bool) bool {
					for _, f := range any {
						if f(s, marked) {
							return true
						}
					}
					return false
				}
				return t, true
			}
		}
	}
	t.holds = anywhere(text)
	return t, true
}

func anywhere(text string) func(*Summary, bool) bool {
	text = strings.ToLower(text)
	return func(s *Summary, _ bool) bool {
		return has(s.URL, text) || has(s.Method, text) || strings.Contains(strconv.Itoa(s.Status), text) ||
			// "get example.com" in quotes
			strings.Contains(text, " ") && has(s.Method+" "+s.URL+" "+strconv.Itoa(s.Status), text)
	}
}

// has is Contains without regard to case. text is in lower case. It avoids a
// copy, because it runs over every record.
func has(s, text string) bool {
	if len(text) == 0 {
		return true
	}
	for i := range len(s) {
		if s[i] >= 0x80 {
			return strings.Contains(strings.ToLower(s), text)
		}
	}
	for i := 0; i+len(text) <= len(s); i++ {
		j := 0
		for j < len(text) && lower(s[i+j]) == text[j] {
			j++
		}
		if j == len(text) {
			return true
		}
	}
	return false
}

func lower(c byte) byte {
	if 'A' <= c && c <= 'Z' {
		return c + 'a' - 'A'
	}
	return c
}

func lowerASCII(s string) string {
	b := []byte(s)
	for i, c := range b {
		b[i] = lower(c)
	}
	return string(b)
}

// condition returns nil if the value makes no sense for the field.
func condition(name, v string) func(*Summary, bool) bool {
	textual := func(get func(*Summary) string) func(*Summary, bool) bool {
		want, equal := strings.CutPrefix(strings.ToLower(v), "=")
		if equal {
			return func(s *Summary, _ bool) bool { return strings.EqualFold(get(s), want) }
		}
		return func(s *Summary, _ bool) bool { return has(get(s), want) }
	}
	numeric := func(read func(string) (float64, bool), get func(*Summary) float64) func(*Summary, bool) bool {
		in := numbers(v, read)
		if in == nil {
			return nil
		}
		return func(s *Summary, _ bool) bool { return in(get(s)) }
	}
	switch name {
	case "host":
		return textual(func(s *Summary) string { return hostOf(s.URL) })
	case "path":
		return textual(func(s *Summary) string { return pathOf(s.URL) })
	case "url":
		return textual(func(s *Summary) string { return s.URL })
	case "type":
		return textual(func(s *Summary) string { return s.Type })
	case "app":
		return textual(func(s *Summary) string { return s.App })
	case "proto":
		return textual(func(s *Summary) string { return s.Proto })
	case "method":
		want := strings.TrimPrefix(v, "=")
		return func(s *Summary, _ bool) bool { return strings.EqualFold(s.Method, want) }
	case "status":
		if len(v) == 3 && strings.EqualFold(v[1:], "xx") && v[0] >= '1' && v[0] <= '5' {
			class := int(v[0] - '0')
			return func(s *Summary, _ bool) bool { return s.Status/100 == class }
		}
		f := numeric(plainNumber, func(s *Summary) float64 { return float64(s.Status) })
		if f == nil {
			return nil
		}
		return func(s *Summary, m bool) bool { return s.Status > 0 && f(s, m) }
	case "size":
		return numeric(byteCount, func(s *Summary) float64 { return float64(s.RespSize) })
	case "time":
		return numeric(milliseconds, func(s *Summary) float64 { return float64(s.Duration) / 1000 })
	case "is":
		switch strings.ToLower(v) {
		case "marked":
			return func(_ *Summary, marked bool) bool { return marked }
		case "changed":
			return func(s *Summary, _ bool) bool { return s.Changed }
		case "error":
			return func(s *Summary, _ bool) bool { return s.Error != "" || s.Status >= 400 }
		case "running":
			return func(s *Summary, _ bool) bool { return !s.Done }
		}
	}
	return nil
}

// numbers reads "5", "=5", ">5", ">=5", "<5", "<=5" or "5-9".
func numbers(v string, read func(string) (float64, bool)) func(float64) bool {
	for _, op := range []string{">=", "<=", ">", "<", "="} {
		rest, ok := strings.CutPrefix(v, op)
		if !ok {
			continue
		}
		n, ok := read(rest)
		if !ok {
			return nil
		}
		switch op {
		case ">=":
			return func(x float64) bool { return x >= n }
		case "<=":
			return func(x float64) bool { return x <= n }
		case ">":
			return func(x float64) bool { return x > n }
		case "<":
			return func(x float64) bool { return x < n }
		}
		return func(x float64) bool { return x == n }
	}
	if a, b, ok := strings.Cut(v, "-"); ok {
		from, ok1 := read(a)
		to, ok2 := read(b)
		if !ok1 || !ok2 {
			return nil
		}
		return func(x float64) bool { return x >= from && x <= to }
	}
	n, ok := read(v)
	if !ok {
		return nil
	}
	return func(x float64) bool { return x == n }
}

func plainNumber(s string) (float64, bool) {
	n, err := strconv.ParseFloat(s, 64)
	return n, err == nil && !math.IsNaN(n)
}

func byteCount(s string) (float64, bool) {
	s = strings.TrimSuffix(strings.ToLower(s), "b")
	unit := 1.0
	for suffix, n := range map[string]float64{"k": 1e3, "m": 1e6, "g": 1e9} {
		if rest, ok := strings.CutSuffix(s, suffix); ok {
			s, unit = rest, n
			break
		}
	}
	n, ok := plainNumber(s)
	return n * unit, ok
}

func milliseconds(s string) (float64, bool) {
	if n, ok := plainNumber(s); ok {
		return n, true
	}
	d, err := time.ParseDuration(strings.ToLower(s))
	return float64(d) / 1e6, err == nil
}

// pathOf returns the address without the scheme and the host.
func pathOf(url string) string {
	if _, rest, ok := strings.Cut(url, "://"); ok {
		url = rest
	}
	if i := strings.IndexAny(url, "/?#"); i >= 0 {
		return url[i:]
	}
	return ""
}
