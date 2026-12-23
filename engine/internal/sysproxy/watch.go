package sysproxy

import "time"

// prober is a backend whose Get is expensive, so it also offers a cheap
// summary of the settings in effect. The summary changes whenever they do.
type prober interface {
	Probe() (string, error)
}

// fullEvery bounds how long a change that the summary does not show, such as
// one to an inactive network service, can go unnoticed.
const fullEvery = 30 * time.Second

// Watch notices when another program replaces our settings. It reads all of
// them only if the summary changed or fullEvery has passed.
type Watch struct {
	b     Backend
	probe string
	full  time.Time // last complete read; zero before the first
	cur   State     // what it found, until Added has looked at it
}

// NewWatch returns a watch on b.
func NewWatch(b Backend) *Watch { return &Watch{b: b} }

// Lost reports whether an entry we set no longer holds. A failed read says
// nothing about the settings, so it reports false and the next call reads
// them again.
func (w *Watch) Lost(ours State, now time.Time) bool {
	probe, cheap := "", false
	if p, ok := w.b.(prober); ok {
		// Taken before the full read, so a change in between is seen next time.
		s, err := p.Probe()
		probe, cheap = s, err == nil
	}
	if cheap && !w.full.IsZero() && probe == w.probe && now.Sub(w.full) < fullEvery {
		return false
	}
	cur, err := w.b.Get()
	if err != nil {
		w.full = time.Time{}
		return false
	}
	w.probe, w.full, w.cur = probe, now, cur
	return !Holds(cur, ours)
}

// Added reports whether the last call to Lost read settings that ours does not
// have, which means a network service appeared. It answers once per read.
func (w *Watch) Added(ours State) bool {
	cur := w.cur
	w.cur = nil
	for k := range cur {
		if _, ok := ours[k]; !ok {
			return true
		}
	}
	return false
}
