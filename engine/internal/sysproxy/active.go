package sysproxy

import (
	"strings"
	"time"
)

// activer is a backend that stores settings per network service and can also
// tell which ones are in effect.
type activer interface {
	Active() (State, error)
}

// settle bounds the wait for the system to apply a rollback.
var settle = 2 * time.Second

// Active returns the settings in effect, which is what Upstream needs: another
// network service may hold a proxy that nothing uses.
//
// stale is the address of an engine whose takeover was just rolled back, or
// empty. The system applies settings with a delay, so Active waits for that
// address to disappear.
func Active(b Backend, stale string) (State, error) {
	a, ok := b.(activer)
	if !ok {
		return b.Get()
	}
	for end := time.Now().Add(settle); ; time.Sleep(50 * time.Millisecond) {
		s, err := a.Active()
		if err != nil || stale == "" || !uses(s, stale) || time.Now().After(end) {
			return s, err
		}
	}
}

func uses(s State, addr string) bool {
	for _, e := range s {
		if e.On && strings.EqualFold(e.Value, addr) {
			return true
		}
	}
	return false
}
