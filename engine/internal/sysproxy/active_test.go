package sysproxy

import (
	"testing"
	"time"
)

// services has settings per service, of which only those in effect count.
type services struct {
	mem
	active []State // successive answers; the last one repeats
}

func (s *services) Active() (State, error) {
	a := s.active[0]
	if len(s.active) > 1 {
		s.active = s.active[1:]
	}
	return a, nil
}

func https(addr string) State {
	return State{"secureweb": {On: true, Value: addr, Scheme: "https"}}
}

func TestUpstreamIgnoresInactiveServices(t *testing.T) {
	m := clashOn()
	m["Ethernet/secureweb"] = Entry{On: true, Value: "old.corp:8080", Scheme: "https"}
	for want, active := range map[string]State{
		"http://127.0.0.1:7890": https("127.0.0.1:7890"),
		"direct":                {},
	} {
		s, err := Active(&services{m, []State{active}}, "")
		if err != nil {
			t.Fatal(err)
		}
		if got, err := Upstream(s); got != want || err != nil {
			t.Errorf("got %q, %v, want %q", got, err, want)
		}
	}
}

func TestActiveWaitsForRollback(t *testing.T) {
	b := &services{active: []State{https(ours), https(ours), https("127.0.0.1:7890")}}
	s, err := Active(b, ours)
	if err != nil || s["secureweb"].Value != "127.0.0.1:7890" {
		t.Errorf("%v, %v", s, err)
	}

	defer func(d time.Duration) { settle = d }(settle)
	settle = 10 * time.Millisecond
	if s, err = Active(&services{active: []State{https(ours)}}, ours); err != nil || !uses(s, ours) {
		t.Errorf("must give up waiting: %v, %v", s, err)
	}
}
