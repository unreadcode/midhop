package sysproxy

import (
	"errors"
	"slices"
	"testing"
)

type mem State

func (m mem) Get() (State, error) {
	s := State{}
	for k, v := range m {
		s[k] = v
	}
	return s, nil
}
func (m mem) Set(s State) error {
	for k, v := range s {
		m[k] = v
	}
	return nil
}

const ours = "127.0.0.1:9080"

func clashOn() mem {
	return mem{
		"Wi-Fi/web":       {On: true, Value: "127.0.0.1:7890", Scheme: "http"},
		"Wi-Fi/secureweb": {On: true, Value: "127.0.0.1:7890", Scheme: "https"},
		"Wi-Fi/socks":     {On: true, Value: "127.0.0.1:7890", Scheme: "socks5"},
		"Wi-Fi/auto":      {Scheme: "pac"},
	}
}

func take(t *testing.T, m mem) (string, *Journal) {
	dir := t.TempDir()
	if err := Take(m, dir, "id", ours); err != nil {
		t.Fatal(err)
	}
	j, err := Load(dir)
	if err != nil || j == nil {
		t.Fatal(j, err)
	}
	return dir, j
}

func up(string) bool   { return true }
func down(string) bool { return false }

func TestTakeAndRestore(t *testing.T) {
	m := clashOn()
	_, j := take(t, m)
	if e := m["Wi-Fi/web"]; !e.On || e.Value != ours {
		t.Fatalf("%+v", e)
	}
	if m["Wi-Fi/socks"].On {
		t.Error("SOCKS still competes")
	}
	plan, _ := Plan(State(m), j, up)
	m.Set(plan)
	for k, want := range clashOn() {
		if !m[k].same(want) {
			t.Errorf("%s = %+v, want %+v", k, m[k], want)
		}
	}
}

func TestDeadOriginalIsTurnedOff(t *testing.T) {
	m := clashOn()
	_, j := take(t, m)
	plan, _ := Plan(State(m), j, down)
	m.Set(plan)
	for k, e := range m {
		if e.On {
			t.Errorf("%s still on: %+v", k, e)
		}
	}
}

func TestRemoteOriginalIsRestoredEvenIfUnreachable(t *testing.T) {
	m := mem{"a/web": {On: true, Value: "proxy.corp:8080", Scheme: "http"}}
	_, j := take(t, m)
	plan, _ := Plan(State(m), j, down)
	if e := plan["a/web"]; !e.On || e.Value != "proxy.corp:8080" {
		t.Errorf("%+v", e)
	}
}

func TestForeignChangeIsLeftAlone(t *testing.T) {
	m := clashOn()
	_, j := take(t, m)
	other := Entry{On: true, Value: "127.0.0.1:1111", Scheme: "http"}
	m["Wi-Fi/web"] = other
	plan, _ := Plan(State(m), j, up)
	if _, ok := plan["Wi-Fi/web"]; ok {
		t.Error("touched a foreign value")
	}
	if e := plan["Wi-Fi/secureweb"]; e.Value != "127.0.0.1:7890" {
		t.Error("untouched entry not restored")
	}
}

func TestRollbackChecksOwner(t *testing.T) {
	m := clashOn()
	dir, _ := take(t, m)
	if _, err := Rollback(m, dir, "someone-else"); err != nil {
		t.Fatal(err)
	}
	if j, _ := Load(dir); j == nil {
		t.Fatal("foreign journal removed")
	}
	if _, err := Rollback(m, dir, "id"); err != nil {
		t.Fatal(err)
	}
	if j, _ := Load(dir); j != nil {
		t.Fatal("journal still there")
	}
}

func TestUpstream(t *testing.T) {
	for _, c := range []struct {
		s    State
		want string
		bad  bool
	}{
		{State(clashOn()), "http://127.0.0.1:7890", false},
		{State{}, "direct", false},
		{State{"s": {On: true, Value: "127.0.0.1:1", Scheme: "socks5"}}, "socks5://127.0.0.1:1", false},
		{State{"p": {On: true, Value: "http://x/p.pac", Scheme: "pac"}}, "", true},
		{State{"lan/server": {On: true, Value: "http=a:1;https=b:2", Scheme: "http"}}, "http://b:2", false},
		{State{"w": {On: true, Value: "a:1", Scheme: "http", Auth: true}}, "", true},
	} {
		got, err := Upstream(c.s)
		if got != c.want || (err != nil) != c.bad {
			t.Errorf("%v: got %q, %v", c.s, got, err)
		}
	}
}

func TestExtendTakesNewService(t *testing.T) {
	m := clashOn()
	dir, _ := take(t, m)
	m["Ethernet/web"] = Entry{Scheme: "http"}
	m["Ethernet/socks"] = Entry{On: true, Value: "127.0.0.1:7890", Scheme: "socks5"} // the upstream we already use
	names, err := Extend(m, dir, "id")
	if err != nil || !slices.Equal(names, []string{"Ethernet"}) {
		t.Fatal(names, err)
	}
	if e := m["Ethernet/web"]; !e.On || e.Value != ours || m["Ethernet/socks"].On {
		t.Errorf("not taken over: %+v", m)
	}
	if names, err := Extend(m, dir, "id"); err != nil || len(names) != 0 {
		t.Errorf("took it twice: %v, %v", names, err)
	}
	j, _ := Load(dir)
	plan, _ := Plan(State(m), j, up)
	m.Set(plan)
	if m["Ethernet/web"].On || !m["Ethernet/socks"].On || m["Wi-Fi/web"].Value != "127.0.0.1:7890" {
		t.Errorf("not given back: %+v", m)
	}
}

func TestExtendLeavesForeignProxyAlone(t *testing.T) {
	for name, e := range map[string]Entry{
		"another proxy": {On: true, Value: "proxy.corp:8080", Scheme: "https"},
		"a password":    {On: true, Value: "127.0.0.1:7890", Scheme: "https", Auth: true},
	} {
		m := clashOn()
		dir, _ := take(t, m)
		m["VPN/web"], m["VPN/secureweb"] = Entry{Scheme: "http"}, e
		if names, err := Extend(m, dir, "id"); err != nil || len(names) != 0 {
			t.Errorf("%s: %v, %v", name, names, err)
		}
		if m["VPN/web"].On || m["VPN/secureweb"] != e {
			t.Errorf("%s: changed to %+v", name, m)
		}
	}
}

func TestExtendDoesNotFight(t *testing.T) {
	m := clashOn()
	dir, _ := take(t, m)
	m["Wi-Fi/web"] = Entry{On: true, Value: "127.0.0.1:1111", Scheme: "http"}
	m["Ethernet/web"] = Entry{Scheme: "http"}
	if names, err := Extend(m, dir, "id"); err != nil || len(names) != 0 || m["Ethernet/web"].On {
		t.Errorf("%v, %v, %+v", names, err, m)
	}
	m = clashOn()
	dir, _ = take(t, m)
	m["Ethernet/web"] = Entry{Scheme: "http"}
	if names, err := Extend(m, dir, "someone-else"); err != nil || len(names) != 0 || m["Ethernet/web"].On {
		t.Errorf("foreign journal: %v, %v, %+v", names, err, m)
	}
}

// A service that was away during an earlier rollback may still point at us.
func TestExtendNeverRestoresOurOwnAddress(t *testing.T) {
	m := clashOn()
	dir, _ := take(t, m)
	m["Ethernet/web"] = Entry{On: true, Value: ours, Scheme: "http"}
	if _, err := Extend(m, dir, "id"); err != nil {
		t.Fatal(err)
	}
	if _, err := Rollback(m, dir, "id"); err != nil {
		t.Fatal(err)
	}
	if m["Ethernet/web"].On {
		t.Error("left pointing at a stopped engine")
	}
}

// refusing changes the first entry and then fails for a new service.
type refusing struct{ mem }

func (r refusing) Set(s State) error {
	if e, ok := s["Ethernet/web"]; ok && e.On {
		r.mem["Ethernet/web"] = e
		return errors.New("refused")
	}
	return r.mem.Set(s)
}

func TestExtendFailureKeepsTheTakeover(t *testing.T) {
	m := clashOn()
	dir, before := take(t, m)
	m["Ethernet/web"], m["Ethernet/secureweb"] = Entry{Scheme: "http"}, Entry{Scheme: "https"}
	if _, err := Extend(refusing{m}, dir, "id"); err == nil {
		t.Fatal("failure not reported")
	}
	j, err := Load(dir)
	if err != nil || j == nil || len(j.Ours) != len(before.Ours) {
		t.Fatalf("journal %+v, %v", j, err)
	}
	if m["Ethernet/web"].On || !Holds(State(m), j.Ours) {
		t.Errorf("half taken over: %+v", m)
	}
}
