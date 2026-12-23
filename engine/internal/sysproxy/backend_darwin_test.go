package sysproxy

import (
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
