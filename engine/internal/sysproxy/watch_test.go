package sysproxy

import (
	"errors"
	"testing"
	"time"
)

// costly counts complete reads and summarises only the active service.
type costly struct {
	mem
	gets             int
	getErr, probeErr error
}

func (c *costly) Get() (State, error) {
	c.gets++
	if c.getErr != nil {
		return nil, c.getErr
	}
	return c.mem.Get()
}

func (c *costly) Probe() (string, error) { return c.mem["Wi-Fi/web"].Value, c.probeErr }

func watched(t *testing.T) (*costly, *Watch, State) {
	m := clashOn()
	m["Ethernet/web"] = Entry{Scheme: "http"}
	_, j := take(t, m)
	c := &costly{mem: m}
	return c, NewWatch(c), j.Ours
}

func TestWatchReadsEverythingOnlyWhenNeeded(t *testing.T) {
	c, w, ours := watched(t)
	start := time.Now()
	for s := time.Duration(0); s < 60*time.Second; s += 2 * time.Second {
		if w.Lost(ours, start.Add(s)) {
			t.Fatal("reported a change that did not happen")
		}
	}
	if c.gets != 2 { // at 0 s and 30 s
		t.Errorf("%d complete reads in a minute, want 2", c.gets)
	}
}

func TestWatchSeesChanges(t *testing.T) {
	other := Entry{On: true, Value: "127.0.0.1:1111", Scheme: "http"}
	c, w, ours := watched(t)
	now := time.Now()
	w.Lost(ours, now)
	c.mem["Wi-Fi/web"] = other
	if !w.Lost(ours, now.Add(2*time.Second)) {
		t.Error("a change to the active service was not seen at once")
	}

	c, w, ours = watched(t)
	w.Lost(ours, now)
	c.mem["Ethernet/web"] = other
	if !w.Lost(ours, now.Add(fullEvery)) {
		t.Error("a change to an inactive service was never seen")
	}
}

func TestWatchRetriesAfterFailure(t *testing.T) {
	c, w, ours := watched(t)
	now := time.Now()
	c.getErr = errors.New("busy")
	if w.Lost(ours, now) {
		t.Error("a failed read was taken for a change")
	}
	c.getErr = nil
	c.mem["Ethernet/web"] = Entry{On: true, Value: "127.0.0.1:1111", Scheme: "http"}
	if !w.Lost(ours, now.Add(2*time.Second)) {
		t.Error("did not read again after a failure")
	}

	c, w, ours = watched(t)
	c.probeErr = errors.New("no summary")
	w.Lost(ours, now)
	w.Lost(ours, now.Add(2*time.Second))
	if c.gets != 2 {
		t.Errorf("%d complete reads without a summary, want 2", c.gets)
	}
}

func TestWatchSeesNewService(t *testing.T) {
	c, w, ours := watched(t)
	now := time.Now()
	if w.Lost(ours, now); w.Added(ours) {
		t.Error("reported a service that is not new")
	}
	c.mem["USB LAN/web"] = Entry{Scheme: "http"}
	if w.Lost(ours, now.Add(fullEvery)) {
		t.Error("a new service was taken for a lost takeover")
	}
	if !w.Added(ours) {
		t.Error("a new service was not seen")
	}
	if w.Lost(ours, now.Add(fullEvery+2*time.Second)); w.Added(ours) {
		t.Error("reported again without a new read")
	}
}
