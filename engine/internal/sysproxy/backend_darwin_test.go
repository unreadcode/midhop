package sysproxy

import (
	"errors"
	"slices"
	"strings"
	"testing"
)

func TestParseActive(t *testing.T) {
	s := parseActive(`<dictionary> {
  ExceptionsList : <array> {
    0 : *.local
    1 : 169.254/16
  }
  HTTPEnable : 1
  HTTPPort : 7890
  HTTPProxy : 127.0.0.1
  HTTPSEnable : 1
  HTTPSPort : 8443
  HTTPSProxy : ::1
  HTTPSUser : me
  ProxyAutoConfigEnable : 1
  ProxyAutoConfigURLString : http://127.0.0.1:33331/commands/pac
  SOCKSEnable : 0
  SOCKSPort : 7891
  SOCKSProxy : 127.0.0.1
  __SCOPED__ : <dictionary> {
    en5 : <dictionary> {
      HTTPEnable : 1
      HTTPPort : 1
      HTTPProxy : wrong
    }
  }
}
`)
	for k, want := range (State{
		"web":       {On: true, Value: "127.0.0.1:7890", Scheme: "http"},
		"secureweb": {On: true, Value: "[::1]:8443", Scheme: "https", Auth: true},
		"socks":     {Value: "127.0.0.1:7891", Scheme: "socks5"},
		"auto":      {On: true, Value: "http://127.0.0.1:33331/commands/pac", Scheme: "pac"},
	}) {
		if s[k] != want {
			t.Errorf("%s = %+v, want %+v", k, s[k], want)
		}
	}
	for k, e := range parseActive("<dictionary> {\n  FTPPassive : 1\n  HTTPEnable : 0\n}\n") {
		if e.On || e.Value != "" {
			t.Errorf("%s = %+v, want off", k, e)
		}
	}
}

func TestSetCallsNoMoreThanNeeded(t *testing.T) {
	var calls []string
	old := ns
	defer func() { ns = old }()
	ns = func(args ...string) (string, error) { calls = append(calls, strings.Join(args, " ")); return "", nil }
	err := networksetup{}.Set(State{
		"Wi-Fi/web":   {On: true, Value: "127.0.0.1:9080", Scheme: "http"}, // which turns it on, too
		"Wi-Fi/socks": {Value: "127.0.0.1:7890", Scheme: "socks5"},
		"Wi-Fi/auto":  {Scheme: "pac"},
	})
	want := []string{
		"-setautoproxystate Wi-Fi off",
		"-setsocksfirewallproxy Wi-Fi 127.0.0.1 7890", "-setsocksfirewallproxystate Wi-Fi off",
		"-setwebproxy Wi-Fi 127.0.0.1 9080",
	}
	if err != nil || !slices.Equal(calls, want) {
		t.Errorf("%q, %v", calls, err)
	}
}

// The service in use comes first: the network works again as soon as it is
// given back, however many others follow.
func TestSetStartsWithServiceInUse(t *testing.T) {
	var calls []string
	oldNS, oldSC := ns, scutil
	defer func() { ns, scutil = oldNS, oldSC }()
	ns = func(args ...string) (string, error) { calls = append(calls, args[1]); return "", nil }
	asked := map[string]string{
		"show State:/Network/Global/IPv4":  "<dictionary> {\n  PrimaryInterface : en1\n  PrimaryService : AB-1\n}\n",
		"show Setup:/Network/Service/AB-1": "<dictionary> {\n  UserDefinedName : Wi-Fi\n}\n",
	}
	off := State{"Ethernet/web": {Scheme: "http"}, "Wi-Fi/web": {Scheme: "http"}, "USB/web": {Scheme: "http"}}
	for _, c := range []struct {
		sc   func(string) (string, error)
		want []string
	}{
		{func(cmd string) (string, error) { return asked[cmd], nil }, []string{"Wi-Fi", "Ethernet", "USB"}},
		{func(string) (string, error) { return "  No such key\n", nil }, []string{"Ethernet", "USB", "Wi-Fi"}}, // offline
		{func(string) (string, error) { return "", errors.New("broken") }, []string{"Ethernet", "USB", "Wi-Fi"}},
	} {
		calls, scutil = nil, c.sc
		if err := (networksetup{}).Set(off); err != nil || !slices.Equal(calls, c.want) {
			t.Errorf("%q, %v, want %q", calls, err, c.want)
		}
	}
}
