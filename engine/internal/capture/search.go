package capture

import (
	"bufio"
	"bytes"
	"fmt"
	"io"
	"slices"
	"strings"
	"sync"
	"time"

	"midhop/internal/content"
)

// needle is a test for what is only on disk.
type needle struct {
	parts    part
	op, text string
	exact    bool
}

type part uint8

const (
	reqHeader part = 1 << iota
	respHeader
	reqBody
	respBody
)

var contentParts = map[string]part{
	"req_header": reqHeader, "resp_header": respHeader, "req_body": reqBody, "resp_body": respBody,
	"content": reqHeader | respHeader | reqBody | respBody,
}

const (
	unknown = iota
	absent
	present
)

// search remembers which records contain a needle. The records are read once
// each, in the background, and only while somebody asks for the results.
type search struct {
	needle
	mu      sync.RWMutex
	verdict []byte // of record i+1
	running bool   // the goroutine; guarded by Store.searchMu, as is used
	used    time.Time
}

const (
	maxSearches = 8
	maxSearched = 64 << 20 // of one body, once decoded
	batch       = 64       // records between two looks at the clock
	readers     = 4
)

func (s *Store) searching() bool {
	s.searchMu.Lock()
	defer s.searchMu.Unlock()
	return len(s.searches) > 0
}

// matcher applies the terms of one query to many records.
type matcher struct {
	s        *Store
	terms    []Term
	searches []*search // for the terms that need one, else nil
	verdicts [][]byte  // what was known at the start
	after    int64
	missing  bool
}

// matcher must be closed. It takes copies instead of keeping locks, which
// queries with the same texts in another order could wait for in a circle.
func (s *Store) matcher(terms []Term, after int64) *matcher {
	m := &matcher{s: s, terms: terms, searches: make([]*search, len(terms)), verdicts: make([][]byte, len(terms)), after: after}
	for i, t := range terms {
		if t.needle.text == "" {
			continue
		}
		sr := s.search(t.needle)
		sr.mu.RLock()
		m.searches[i], m.verdicts[i] = sr, slices.Clone(sr.verdict)
		sr.mu.RUnlock()
	}
	return m
}

func (m *matcher) match(sum *Summary, marked bool) bool {
	// What the summary tells comes first, so that no content is searched
	// without need.
	for _, t := range m.terms {
		if t.holds != nil && t.holds(sum, marked) == t.not {
			return false
		}
	}
	ok := true
	for i, t := range m.terms {
		if m.searches[i] == nil {
			continue
		}
		v := byte(unknown)
		if known := m.verdicts[i]; sum.ID <= int64(len(known)) {
			v = known[sum.ID-1]
		}
		if v == unknown {
			// A running request is not searched before its end.
			m.missing = m.missing || sum.Done
			ok = false
		} else if (v == present) == t.not {
			ok = false
		}
	}
	return ok
}

// close ends the use of the verdicts and has the missing ones looked up.
func (m *matcher) close() (searching bool) {
	for _, sr := range m.searches {
		if sr != nil && m.missing {
			m.s.look(sr, m.after)
		}
	}
	return m.missing
}

func (s *Store) search(n needle) *search {
	s.searchMu.Lock()
	defer s.searchMu.Unlock()
	sr := s.searches[n]
	if sr == nil {
		if s.searches == nil {
			s.searches = map[needle]*search{}
		}
		if len(s.searches) >= maxSearches {
			var oldest *search
			for _, o := range s.searches {
				if oldest == nil || o.used.Before(oldest.used) {
					oldest = o
				}
			}
			delete(s.searches, oldest.needle)
		}
		sr = &search{needle: n}
		s.searches[n] = sr
	}
	sr.used = time.Now()
	return sr
}

// look starts reading the records without a verdict, unless that is going on.
func (s *Store) look(sr *search, after int64) {
	s.searchMu.Lock()
	defer s.searchMu.Unlock()
	if sr.running {
		return
	}
	sr.running = true
	go func() {
		defer func() {
			s.searchMu.Lock()
			sr.running = false
			s.searchMu.Unlock()
			s.version.Add(1) // results to fetch, perhaps with more to look at
		}()
		// Results show up while the search goes on. It stops when nobody asks
		// for them any more, such as after another letter was typed.
		next := s.Count()
		for start := time.Now(); next > after && time.Since(start) < 200*time.Millisecond; {
			next = s.lookAt(sr, next, after)
		}
	}()
}

// lookAt reads a few records without a verdict, from one ID down to another,
// and returns where to go on. Newer ones come first, because they are what
// the user is waiting for.
func (s *Store) lookAt(sr *search, from, after int64) int64 {
	ss := s.all()
	var ids []int64
	sr.mu.RLock()
	i := from
	for ; i > after && len(ids) < batch; i-- {
		if i <= int64(len(sr.verdict)) && sr.verdict[i-1] != unknown {
			continue
		}
		if st := ss[i-1].state.Load(); st.tx == nil && !st.gone {
			ids = append(ids, i)
		}
	}
	sr.mu.RUnlock()
	found := make([]byte, len(ids))
	var wg sync.WaitGroup
	for r := range readers {
		wg.Go(func() {
			for i := r; i < len(ids); i += readers {
				found[i] = absent
				if s.contains(ids[i], sr.needle) {
					found[i] = present
				}
			}
		})
	}
	wg.Wait()
	sr.mu.Lock()
	if n := len(ss) - len(sr.verdict); n > 0 {
		sr.verdict = append(sr.verdict, make([]byte, n)...)
	}
	for i, id := range ids {
		sr.verdict[id-1] = found[i]
	}
	sr.mu.Unlock()
	return i
}

func (s *Store) contains(id int64, n needle) bool {
	r, _, err := s.Get(id)
	if err != nil {
		return false
	}
	if n.parts&(reqHeader|respHeader) != 0 {
		if test, err := textual(n.op, n.text, n.exact); err == nil {
			for part, header := range map[part]string{reqHeader: r.ReqHeader, respHeader: r.RespHeader + r.RespTrail} {
				if n.parts&part == 0 {
					continue
				}
				for line := range strings.Lines(header) {
					if line = strings.TrimRight(line, "\r\n"); line != "" && test(line) {
						return true
					}
				}
			}
		}
	}
	return n.parts&reqBody != 0 && s.bodyMatches(&r.Req, r.ReqHeader, n) ||
		n.parts&respBody != 0 && s.bodyMatches(&r.Resp, r.RespHeader, n)
}

func (s *Store) bodyMatches(b *Body, header string, n needle) bool {
	if b.Stored == 0 {
		return false
	}
	typ, _, _ := strings.Cut(strings.ToLower(HeaderValue(header, "Content-Type")), "/")
	switch strings.TrimSpace(typ) {
	case "image", "video", "audio", "font":
		return false
	}
	raw := b.Open(s.Dir)
	defer raw.Close()
	var src io.Reader = raw
	if enc := b.Encoding(header); enc != "" {
		if src = content.Decoder(enc, raw); src == nil {
			return false
		}
	}
	src = io.LimitReader(src, maxSearched)
	if n.op != "contains" {
		re, err := expression(n.op, n.text, n.exact)
		return err == nil && re.MatchReader(bufio.NewReaderSize(src, 32<<10))
	}
	text := n.text
	if !n.exact {
		text = lowerASCII(text)
	}
	texts := [][]byte{[]byte(text)}
	if esc := escaped(text); esc != text {
		texts = append(texts, []byte(esc))
	}
	return readerContains(src, texts, n.exact)
}

// escaped writes a text the way many servers write it into JSON: "\u4f60".
func escaped(text string) string {
	var b strings.Builder
	for _, r := range text {
		switch {
		case r < 0x80:
			b.WriteRune(r)
		case r < 0x10000:
			fmt.Fprintf(&b, `\u%04x`, r)
		default:
			r -= 0x10000
			fmt.Fprintf(&b, `\u%04x\u%04x`, 0xd800+r>>10, 0xdc00+r&0x3ff)
		}
	}
	return b.String()
}

// readerContains looks for texts in pieces that overlap. Unless exact, they
// are in ASCII lower case.
func readerContains(r io.Reader, texts [][]byte, exact bool) bool {
	keep := 0
	for _, t := range texts {
		keep = max(keep, len(t)-1)
	}
	buf := make([]byte, keep+32<<10)
	have := 0
	for {
		n, err := r.Read(buf[have:])
		for i := have; i < have+n && !exact; i++ {
			buf[i] = lower(buf[i])
		}
		have += n
		for _, t := range texts {
			if bytes.Contains(buf[:have], t) {
				return true
			}
		}
		if err != nil {
			return false
		}
		if have > keep {
			copy(buf, buf[have-keep:have])
			have = keep
		}
	}
}
