package main

import (
	"net/url"
	"slices"
	"strings"
	"time"

	"tapira/internal/capture"
	"tapira/internal/engine"
)

// settled gives the engine a moment to note what a program that has just
// ended did last.
func settled(s *capture.Store) {
	for i := 0; i < 10 && s.Count() == 0; i++ {
		time.Sleep(10 * time.Millisecond)
	}
}

// hint explains why a run shows less than one would expect. Otherwise the
// program seems to work and Tapira seems not to.
func hint(s *capture.Store) string {
	if s.Count() == 0 {
		return "No request came through. Programs that ignore the proxy variables, such as native Mac apps, " +
			"are captured only by \"tapira serve --system-proxy\" or the app."
	}
	var hosts []string
	list, _ := s.List(capture.Filter{}, 0, int(s.Count()))
	for _, r := range list {
		if r.Kind != "event" || !strings.HasPrefix(r.Error, engine.RefusedByClient) {
			continue
		}
		if u, err := url.Parse(r.URL); err == nil && !slices.Contains(hosts, u.Hostname()) {
			hosts = append(hosts, u.Hostname())
		}
	}
	if len(hosts) == 0 {
		return ""
	}
	shown := hosts[:min(len(hosts), 3)]
	names := strings.Join(shown, ",")
	more := ""
	if len(hosts) > len(shown) {
		more = " and others"
	}
	return "The program does not trust the Tapira certificate, so its connections to " + strings.Join(shown, ", ") + more + " failed. " +
		"If it uses the trust settings of the system, run \"tapira ca install\" once. " +
		"To let it connect without being read, add --passthrough " + names + "."
}
