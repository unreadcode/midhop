package control

import (
	"testing"

	"midhop/internal/capture"
)

// Each step to a connection counts at least a microsecond, so together they
// may take longer than the clock of Windows says that the answer did.
func TestTimingsOfACoarseClock(t *testing.T) {
	s, _ := newAPI(t)
	for _, c := range []struct {
		setup          capture.Setup
		wait           int64
		blocked, dns   float64
		connect, waits float64
	}{
		{capture.Setup{DNS: 15625, Connect: 1}, 15625, 0, 15.625, 0.001, 0},
		{capture.Setup{At: 15625, DNS: 1, Connect: 1}, 15625, 15.625, 0.001, 0.001, 0},
		{capture.Setup{At: 100, DNS: 200, Connect: 300, TLS: 400}, 1500, 0.1, 0.2, 0.7, 0.5},
		{capture.Setup{At: -5000, Connect: 300}, 1500, 0, 0, 0, 1.5}, // before the request
	} {
		h := (&Engine{Store: s}).harEntry(&capture.Record{Method: "GET", URL: "http://a.test/", Setup: &c.setup, FirstByte: c.wait, Duration: c.wait})
		if g := h.Timings; g.Blocked != c.blocked || g.DNS != c.dns || g.Connect != c.connect || g.Wait != c.waits {
			t.Errorf("%+v: %+v", c.setup, g)
		}
	}
}
