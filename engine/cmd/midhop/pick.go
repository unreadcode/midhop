package main

import (
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"

	"midhop/internal/capture"
	"midhop/internal/control"
)

// pick is the choice of requests that "ls" and "export" share.
type pick struct {
	where []capture.Condition
	since time.Duration
	last  int
	ids   []int64
	dir   string // the session, or "" for the latest
}

var (
	statusPattern = regexp.MustCompile(`^([1-9]\d\d|[1-5][xX][xX])(?:-([1-9]\d\d|[1-5][xX][xX]))?$`)
	hostPattern   = regexp.MustCompile(`^(\[[0-9a-fA-F:.]+\]|[^\s/:?#@\[\]]+)(:\d+)?$`)
	methodPattern = regexp.MustCompile(`^[A-Za-z][A-Za-z_-]*$`)
)

// once adds a flag that has a value, and refuses an empty one: it is most
// likely a variable of a script that is not set, and would choose everything.
func once(fs *flag.FlagSet, name, usage string, set func(string) error) {
	seen := false
	fs.Func(name, usage, func(v string) error {
		if seen {
			return errors.New("given twice")
		}
		if seen = true; strings.TrimSpace(v) == "" {
			return errors.New("the value is empty")
		}
		return set(v)
	})
}

func (p *pick) flags(fs *flag.FlagSet) {
	add := func(field, op, value string) error {
		p.where = append(p.where, capture.Condition{Field: field, Op: op, Value: value})
		return nil
	}
	once(fs, "host", "only this `host`, such as example.com, *.example.com or localhost:3000; without a port, on any", func(v string) error {
		m := hostPattern.FindStringSubmatch(v)
		if m == nil {
			return errors.New("use a name such as example.com or *.example.com")
		}
		name := strings.ReplaceAll(regexp.QuoteMeta(m[1]), `\*`, `[^/?#]*`)
		switch m[2] {
		case "":
			return add("host", "matches", `^`+name+`(:\d+)?$`)
		case ":80", ":443": // the field "host" does not tell the usual ports
			scheme := map[string]string{":80": "http", ":443": "https"}[m[2]]
			return add("url", "matches", `^(`+scheme+`://`+name+`|(\w+://)?`+name+m[2]+`)([/?#]|$)`)
		}
		return add("host", "matches", `^`+name+m[2]+`$`)
	})
	once(fs, "status", "only this `status`, such as 404, 4xx or 500-599", func(v string) error {
		m := statusPattern.FindStringSubmatch(v)
		if m == nil {
			return errors.New("use 404, 4xx or 500-599")
		}
		if m[2] == "" {
			return add("status", "is", m[1])
		}
		if strings.ToLower(m[1]) > strings.ToLower(m[2]) {
			return errors.New("the range is upside down")
		}
		_ = add("status", "ge", m[1])
		return add("status", "le", m[2])
	})
	once(fs, "method", "only this `method`, such as POST", func(v string) error {
		if !methodPattern.MatchString(v) {
			return errors.New("use a method such as POST")
		}
		return add("method", "is", v)
	})
	once(fs, "url", "only addresses that contain this `text`", func(v string) error { return add("url", "contains", v) })
	once(fs, "app", "only programs whose name contains this `text`", func(v string) error { return add("app", "contains", v) })
	fs.BoolFunc("failed", "only what went wrong: no answer, a status from 400 on, or an error of gRPC, GraphQL or JSON-RPC", func(v string) error {
		on, err := strconv.ParseBool(v)
		if err == nil && on {
			err = add("state", "is", "error")
		}
		return err
	})
	once(fs, "since", "only what started within this `time`, such as 30s, 10m or 2h", func(v string) (err error) {
		if p.since, err = time.ParseDuration(v); err != nil || p.since <= 0 {
			return errors.New("use a time such as 30s, 10m or 2h")
		}
		return nil
	})
	once(fs, "last", "only the last `N` of those that match", func(v string) (err error) {
		if p.last, err = strconv.Atoi(v); err != nil || p.last < 1 {
			return errors.New("use a number from 1 on")
		}
		return nil
	})
}

// parse reads flags, IDs and the session in any order.
func (p *pick) parse(fs *flag.FlagSet, about string, args []string) error {
	fs.SetOutput(io.Discard) // main prints the error, without all the flags
	fs.Usage = func() {}
	for {
		if err := fs.Parse(args); errors.Is(err, flag.ErrHelp) {
			fmt.Fprint(os.Stderr, about, "\nFlags:\n")
			fs.SetOutput(os.Stderr)
			fs.PrintDefaults()
			return err
		} else if err != nil {
			return err
		}
		if fs.NArg() == 0 {
			return nil
		}
		v := fs.Arg(0)
		args = fs.Args()[1:]
		if strings.Trim(v, "0123456789") == "" && v != "" {
			id, err := strconv.ParseInt(v, 10, 64)
			if err != nil {
				return err
			}
			p.ids = append(p.ids, id)
			continue
		}
		if fi, err := os.Stat(v); err != nil || !fi.IsDir() {
			return fmt.Errorf("%q is neither the ID of a request nor the directory of a session", v)
		}
		if p.dir != "" {
			return errors.New("more than one session given")
		}
		p.dir = v
	}
}

// open finds the session.
func (p *pick) open() (*capture.Store, error) {
	var args []string
	if p.dir != "" {
		args = []string{p.dir}
	}
	dir, err := session(args)
	if err != nil {
		return nil, err
	}
	return capture.View(dir)
}

// from returns the chosen requests in the order they started. For a HAR file,
// what it cannot hold is left out.
func (p *pick) from(s *capture.Store, har bool) ([]capture.Summary, error) {
	terms, err := capture.Compile(p.where)
	if err != nil {
		return nil, err
	}
	for _, id := range p.ids {
		r, _, err := s.Get(id)
		if errors.Is(err, capture.ErrNoRecord) {
			return nil, fmt.Errorf("no finished request %d in this session", id)
		} else if err != nil {
			return nil, err
		}
		if har && !control.InHAR(r.Kind) {
			return nil, fmt.Errorf("%d is not a request but a record of kind %q, which a HAR file cannot hold", id, r.Kind)
		}
	}
	list, _ := s.List(capture.Filter{Terms: terms}, 0, int(s.Count()))
	from := time.Now().Add(-p.since).UnixMilli()
	list = slices.DeleteFunc(list, func(r capture.Summary) bool {
		return har && !control.InHAR(r.Kind) || p.since > 0 && r.Start < from || p.ids != nil && !slices.Contains(p.ids, r.ID)
	})
	if p.last > 0 {
		list = list[max(0, len(list)-p.last):]
	}
	return list, nil
}
