package sysproxy

import (
	"errors"
	"fmt"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"

	"midhop/internal/home"
)

type networksetup struct{}

// New returns the macOS backend.
func New() (Backend, error) { return networksetup{}, nil }

// ns is replaced in tests, which must not change the settings.
var ns = func(args ...string) (string, error) {
	out, err := exec.Command("/usr/sbin/networksetup", args...).CombinedOutput()
	// networksetup reports some failures with exit status 0.
	if s := string(out); err != nil || strings.Contains(s, "** Error") || strings.Contains(s, "requires admin") {
		return "", fmt.Errorf("networksetup %s: %v: %s", args[0], err, strings.TrimSpace(s))
	}
	return string(out), nil
}

// scutil runs one command of scutil. It is replaced in tests.
var scutil = func(command string) (string, error) {
	c := exec.Command("/usr/sbin/scutil")
	c.Stdin = strings.NewReader(command + "\n")
	out, err := c.Output()
	return string(out), err
}

var kinds = []struct{ name, scheme, get, set, state string }{
	{"web", "http", "-getwebproxy", "-setwebproxy", "-setwebproxystate"},
	{"secureweb", "https", "-getsecurewebproxy", "-setsecurewebproxy", "-setsecurewebproxystate"},
	{"socks", "socks5", "-getsocksfirewallproxy", "-setsocksfirewallproxy", "-setsocksfirewallproxystate"},
	{"auto", "pac", "-getautoproxyurl", "-setautoproxyurl", "-setautoproxystate"},
}

func fields(s string) map[string]string {
	m := map[string]string{}
	for _, l := range strings.Split(s, "\n") {
		if k, v, ok := strings.Cut(l, ":"); ok {
			m[strings.TrimSpace(k)] = strings.TrimSpace(v)
		}
	}
	return m
}

func (networksetup) Get() (State, error) {
	list, err := ns("-listallnetworkservices")
	if err != nil {
		return nil, err
	}
	st := State{}
	for i, svc := range strings.Split(strings.TrimSpace(list), "\n") {
		if i == 0 || svc == "" || strings.HasPrefix(svc, "*") { // note line, disabled service
			continue
		}
		for _, k := range kinds {
			out, err := ns(k.get, svc)
			if err != nil {
				return nil, err
			}
			f := fields(out)
			e := Entry{Scheme: k.scheme, On: f["Enabled"] == "Yes", Auth: f["Authenticated Proxy Enabled"] == "1"}
			if k.scheme == "pac" {
				if f["URL"] != "(null)" {
					e.Value = f["URL"]
				}
			} else if f["Server"] != "" {
				e.Value = net.JoinHostPort(f["Server"], f["Port"])
			}
			st[svc+"/"+k.name] = e
		}
	}
	return st, nil
}

// Probe returns the settings in effect for the active network service, from
// SCDynamicStore. It takes one process where Get takes four per service.
func (networksetup) Probe() (string, error) {
	out, err := exec.Command("/usr/sbin/scutil", "--proxy").Output()
	if err == nil && len(out) == 0 {
		err = errors.New("scutil --proxy: no output")
	}
	return string(out), err
}

// Active returns the settings Probe shows, one entry per kind.
func (n networksetup) Active() (State, error) {
	out, err := n.Probe()
	if err != nil {
		return nil, err
	}
	return parseActive(out), nil
}

// parseActive reads the top level of scutil's output. Nested dictionaries
// belong to single interfaces.
func parseActive(out string) State {
	f, depth := map[string]string{}, 0
	for _, l := range strings.Split(out, "\n") {
		l = strings.TrimSpace(l)
		if k, v, ok := strings.Cut(l, " : "); ok && depth == 1 {
			f[k] = v
		}
		if strings.HasSuffix(l, "> {") {
			depth++
		} else if l == "}" {
			depth--
		}
	}
	st := State{}
	for _, k := range kinds {
		name := map[string]string{"http": "HTTP", "https": "HTTPS", "socks5": "SOCKS", "pac": "ProxyAutoConfig"}[k.scheme]
		e := Entry{Scheme: k.scheme, On: f[name+"Enable"] == "1", Auth: f[name+"User"] != ""}
		if k.scheme == "pac" {
			e.Value = f[name+"URLString"]
		} else if h := f[name+"Proxy"]; h != "" {
			e.Value = net.JoinHostPort(h, f[name+"Port"])
		}
		st[k.name] = e
	}
	return st
}

// inUse names the network service that carries the traffic, or returns "" if
// that is unknown.
func inUse() string {
	get := func(key, field string) string {
		out, err := scutil("show " + key)
		if err != nil {
			return ""
		}
		for _, l := range strings.Split(out, "\n") {
			if k, v, ok := strings.Cut(strings.TrimSpace(l), " : "); ok && k == field {
				return v
			}
		}
		return ""
	}
	id := get("State:/Network/Global/IPv4", "PrimaryService")
	if id == "" {
		return ""
	}
	return get("Setup:/Network/Service/"+id, "UserDefinedName")
}

// Set starts with the service in use. All of them can take seconds, and only
// that one decides when the network works again.
func (networksetup) Set(s State) error {
	var first error
	order, current := keys(s), inUse()
	slices.SortStableFunc(order, func(a, b string) int {
		switch x, y := service(a) == current, service(b) == current; {
		case x == y:
			return 0
		case x:
			return -1
		}
		return 1
	})
	for _, key := range order {
		e, i := s[key], strings.LastIndex(key, "/")
		svc, name := key[:i], key[i+1:]
		for _, k := range kinds {
			if k.name != name {
				continue
			}
			var err error
			set := e.Value != ""
			if set {
				if k.scheme == "pac" {
					_, err = ns(k.set, svc, e.Value)
				} else if h, p, serr := net.SplitHostPort(e.Value); serr == nil {
					_, err = ns(k.set, svc, h, p)
				} else {
					err = serr
				}
			}
			// Setting a value also turns it on, so the state comes last, and
			// "on" needs no call of its own.
			if !e.On || !set || err != nil {
				state := "off"
				if e.On {
					state = "on"
				}
				if _, serr := ns(k.state, svc, state); err == nil {
					err = serr
				}
			}
			if err != nil && first == nil {
				first = err // keep going: the other services still matter
			}
		}
	}
	return first
}

func agentPath() (string, error) {
	h, err := os.UserHomeDir()
	return filepath.Join(h, "Library", "LaunchAgents", "midhop.recover.plist"), err
}

// InstallLogin registers a check that runs at every login.
func InstallLogin(exe string) error {
	p, err := agentPath()
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
		return err
	}
	esc := strings.NewReplacer("&", "&amp;", "<", "&lt;", ">", "&gt;").Replace
	env := ""
	if v := os.Getenv("MIDHOP_HOME"); v != "" {
		env = "<key>EnvironmentVariables</key><dict><key>MIDHOP_HOME</key><string>" + esc(v) + "</string></dict>\n"
	}
	return home.WriteAtomic(p, []byte(`<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>midhop.recover</string>
<key>ProgramArguments</key><array><string>`+esc(exe)+`</string><string>recover</string></array>
<key>RunAtLoad</key><true/>
`+env+`</dict></plist>
`))
}

// RemoveLogin undoes InstallLogin.
func RemoveLogin() error {
	p, err := agentPath()
	if err != nil {
		return err
	}
	if err := os.Remove(p); !os.IsNotExist(err) {
		return err
	}
	return nil
}
