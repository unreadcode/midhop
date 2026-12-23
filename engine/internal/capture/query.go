package capture

import (
	"fmt"
	"math"
	"regexp"
	"strconv"
	"strings"
	"time"
)

// Condition is one line of the filter form.
//
// Fields that are texts: "summary" (the method, the address, the
// operation or the status), "url", "host", "path", "operation" (of GraphQL or
// JSON-RPC, with or without its kind), "method", "app", "type", "proto", and
// those that are read from disk: "req_header", "resp_header", "req_body", "resp_body" and
// "content", which is all four. Their operators are "contains", "is",
// "starts", "ends", "like" (with * and ?, for the whole text) and "matches"
// (a regular expression). Headers are compared line by line.
//
// "status", "size" and "time" are numbers, with "is", "gt", "ge", "lt" and
// "le". "status" also knows "4xx", "size" units like "10k" and "time" units
// like "1s"; without one they are bytes and milliseconds.
//
// "state" is "marked", "changed", "error" or "running".
type Condition struct {
	Field string `json:"field"`
	Op    string `json:"op"`
	Not   bool   `json:"not"`
	Value string `json:"value"`
	Case  bool   `json:"case"` // tells capital letters from small ones
}

// Term is a condition that is ready to be applied.
type Term struct {
	not    bool
	holds  func(sum *Summary, marked bool) bool
	needle needle // looks at the content instead, if set
}

// Compile prepares conditions, all of which must hold. One without a value is
// left out, because the list is filtered while the form is filled in.
func Compile(conditions []Condition) (terms []Term, err error) {
	for _, c := range conditions {
		if c.Value == "" {
			continue
		}
		t := Term{not: c.Not}
		if parts := contentParts[c.Field]; parts != 0 {
			t.needle = needle{parts: parts, op: c.Op, text: c.Value, exact: c.Case}
			if _, err = textual(c.Op, c.Value, c.Case); err != nil {
				return nil, err
			}
		} else if t.holds, err = c.compile(); err != nil {
			return nil, err
		}
		terms = append(terms, t)
	}
	return terms, nil
}

var texts = map[string]func(*Summary) string{
	"url":    func(s *Summary) string { return s.URL },
	"host":   func(s *Summary) string { return hostOf(s.URL) },
	"path":   func(s *Summary) string { return pathOf(s.URL) },
	"method": func(s *Summary) string { return s.Method },
	"app":    func(s *Summary) string { return s.App },
	"type":   func(s *Summary) string { return s.Type },
	"proto":  func(s *Summary) string { return s.Proto },
}

func (c Condition) compile() (func(*Summary, bool) bool, error) {
	number := func(read func(string) (float64, bool), get func(*Summary) float64) (func(*Summary, bool) bool, error) {
		n, ok := read(strings.TrimSpace(c.Value))
		if !ok {
			return nil, fmt.Errorf("%q is not a number", c.Value)
		}
		in := compare(c.Op, n)
		if in == nil {
			return nil, c.unknownOp()
		}
		return func(s *Summary, _ bool) bool { return in(get(s)) }, nil
	}
	switch c.Field {
	case "status":
		v := strings.TrimSpace(c.Value)
		if len(v) == 3 && strings.EqualFold(v[1:], "xx") && v[0] >= '1' && v[0] <= '5' {
			// "4xx" is a range, so that it also has a lower and an upper end.
			from := float64(v[0]-'0') * 100
			var in func(float64) bool
			switch c.Op {
			case "is":
				in = func(x float64) bool { return x >= from && x < from+100 }
			case "gt", "le":
				in = compare(c.Op, from+99)
			default:
				in = compare(c.Op, from)
			}
			if in == nil {
				return nil, c.unknownOp()
			}
			return func(s *Summary, _ bool) bool { return s.Status > 0 && in(float64(s.Status)) }, nil
		}
		f, err := number(plainNumber, func(s *Summary) float64 { return float64(s.Status) })
		if err != nil {
			return nil, err
		}
		return func(s *Summary, m bool) bool { return s.Status > 0 && f(s, m) }, nil
	case "size":
		return number(byteCount, func(s *Summary) float64 { return float64(s.RespSize) })
	case "time":
		return number(milliseconds, func(s *Summary) float64 { return float64(s.Duration) / 1000 })
	case "state":
		switch c.Value {
		case "marked":
			return func(_ *Summary, marked bool) bool { return marked }, nil
		case "changed":
			return func(s *Summary, _ bool) bool { return s.Changed }, nil
		case "error":
			return func(s *Summary, _ bool) bool { return s.failed() }, nil
		case "running":
			return func(s *Summary, _ bool) bool { return !s.Done }, nil
		}
		return nil, fmt.Errorf("unknown state %q", c.Value)
	}
	f, err := textual(c.Op, c.Value, c.Case)
	if err != nil {
		return nil, err
	}
	if c.Field == "summary" {
		// "get https://example.com" is one text, too.
		joined := c.Op == "contains" && strings.Contains(c.Value, " ")
		return func(s *Summary, _ bool) bool {
			return f(s.URL) || f(s.Method) || s.Op != "" && f(s.Op) || s.Status > 0 && f(strconv.Itoa(s.Status)) ||
				joined && f(s.Method+" "+s.URL+" "+strconv.Itoa(s.Status))
		}, nil
	}
	if c.Field == "operation" {
		// "Login" is all of "mutation Login", too.
		return func(s *Summary, _ bool) bool {
			_, name, _ := strings.Cut(s.Op, " ")
			return f(s.Op) || name != "" && f(name)
		}, nil
	}
	get := texts[c.Field]
	if get == nil {
		return nil, fmt.Errorf("unknown field %q", c.Field)
	}
	return func(s *Summary, _ bool) bool { return f(get(s)) }, nil
}

func (c Condition) unknownOp() error { return fmt.Errorf("unknown operator %q", c.Op) }

// textual returns the test for one text.
func textual(op, value string, exact bool) (func(string) bool, error) {
	if op == "contains" {
		if exact {
			return func(s string) bool { return strings.Contains(s, value) }, nil
		}
		value = strings.ToLower(value)
		return func(s string) bool { return has(s, value) }, nil
	}
	if op == "is" {
		if exact {
			return func(s string) bool { return s == value }, nil
		}
		return func(s string) bool { return strings.EqualFold(s, value) }, nil
	}
	re, err := expression(op, value, exact)
	if err != nil {
		return nil, err
	}
	return re.MatchString, nil
}

// expression writes a test as a regular expression, which can also read a long
// text piece by piece. Go's take linear time, whatever the user types.
func expression(op, value string, exact bool) (*regexp.Regexp, error) {
	flags := "(?is)"
	if exact {
		flags = "(?s)"
	}
	quoted := regexp.QuoteMeta(value)
	switch op {
	case "contains":
	case "is":
		quoted = `\A` + quoted + `\z`
	case "starts":
		quoted = `\A` + quoted
	case "ends":
		quoted += `\z`
	case "like":
		quoted = `\A` + strings.NewReplacer(`\*`, `.*`, `\?`, `.`).Replace(quoted) + `\z`
	case "matches":
		quoted, flags = value, strings.Replace(flags, "s", "", 1)
		if exact {
			flags = ""
		}
	default:
		return nil, fmt.Errorf("unknown operator %q", op)
	}
	return regexp.Compile(flags + quoted)
}

func compare(op string, n float64) func(float64) bool {
	switch op {
	case "is":
		return func(x float64) bool { return x == n }
	case "gt":
		return func(x float64) bool { return x > n }
	case "ge":
		return func(x float64) bool { return x >= n }
	case "lt":
		return func(x float64) bool { return x < n }
	case "le":
		return func(x float64) bool { return x <= n }
	}
	return nil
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
