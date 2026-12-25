// Package update asks GitHub whether there is a newer release. It downloads
// nothing: the user is only told, and gets the page of the release.
package update

import (
	"cmp"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"regexp"
	"strconv"
	"strings"
	"time"

	"midhop/internal/dial"
)

const (
	releases = "https://api.github.com/repos/unreadcode/midhop/releases?per_page=30"
	page     = "https://github.com/unreadcode/midhop/releases/tag/"

	patience = 20 * time.Second
	maxList  = 8 << 20
)

// Release is one that is newer than this program. It is empty if there is none.
type Release struct {
	Version string `json:"version"` // without the v
	URL     string `json:"url"`     // its page
}

// Checker looks for releases after Current.
type Checker struct {
	Current string // a build without a release has no version, and never asks
	Dialer  *dial.Dialer

	from string // in tests, instead of GitHub
}

// Newer returns the newest release after the current one. Previews are only
// offered to those who already use one.
func (c *Checker) Newer(ctx context.Context) (Release, error) {
	now, ok := parse(c.Current)
	if !ok {
		return Release{}, nil
	}
	ctx, cancel := context.WithTimeout(ctx, patience)
	defer cancel()
	from := cmp.Or(c.from, releases)
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, from, nil)
	if err != nil {
		return Release{}, err
	}
	// Says nothing about the user or this copy, not even its version.
	req.Header.Set("User-Agent", "Midhop")
	req.Header.Set("Accept", "application/vnd.github+json")
	client := &http.Client{Transport: &http.Transport{
		DisableKeepAlives: true, // the next time is tomorrow
		DialContext:       func(ctx context.Context, _, addr string) (net.Conn, error) { return c.Dialer.Dial(ctx, addr) },
	}}
	resp, err := client.Do(req)
	if err != nil {
		return Release{}, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return Release{}, fmt.Errorf("GitHub answered %s", resp.Status)
	}
	var list []struct {
		Tag        string `json:"tag_name"`
		Draft      bool   `json:"draft"`
		Prerelease bool   `json:"prerelease"`
	}
	if err := json.NewDecoder(io.LimitReader(resp.Body, maxList)).Decode(&list); err != nil {
		return Release{}, fmt.Errorf("the list of releases: %w", err)
	}
	best, found := now, Release{}
	for _, r := range list {
		v, ok := parse(r.Tag)
		if !ok || r.Draft || (r.Prerelease || v.pre != "") && now.pre == "" || compare(v, best) <= 0 {
			continue
		}
		best, found = v, Release{Version: strings.TrimPrefix(r.Tag, "v"), URL: page + r.Tag}
	}
	return found, nil
}

// version is a semantic version. What parse accepts is safe in a URL.
type version struct {
	numbers [3]int
	pre     string
}

var form = regexp.MustCompile(`^v?(\d{1,6})\.(\d{1,6})\.(\d{1,6})(?:-([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?$`)

func parse(s string) (v version, ok bool) {
	m := form.FindStringSubmatch(s)
	if m == nil {
		return v, false
	}
	for i := range v.numbers {
		v.numbers[i], _ = strconv.Atoi(m[i+1])
	}
	v.pre = m[4]
	return v, true
}

func compare(a, b version) int {
	for i := range a.numbers {
		if c := cmp.Compare(a.numbers[i], b.numbers[i]); c != 0 {
			return c
		}
	}
	switch {
	case a.pre == b.pre:
		return 0
	case a.pre == "": // the release comes after its previews
		return 1
	case b.pre == "":
		return -1
	}
	as, bs := strings.Split(a.pre, "."), strings.Split(b.pre, ".")
	for i := range min(len(as), len(bs)) {
		if c := comparePart(as[i], bs[i]); c != 0 {
			return c
		}
	}
	return cmp.Compare(len(as), len(bs))
}

// comparePart puts numbers before words.
func comparePart(a, b string) int {
	an, aErr := strconv.ParseUint(a, 10, 64)
	bn, bErr := strconv.ParseUint(b, 10, 64)
	switch {
	case aErr == nil && bErr == nil:
		return cmp.Compare(an, bn)
	case aErr == nil:
		return -1
	case bErr == nil:
		return 1
	}
	return strings.Compare(a, b)
}
