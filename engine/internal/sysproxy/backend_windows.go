package sysproxy

import (
	"fmt"
	"os/exec"
	"runtime"
	"strings"
	"syscall"
	"unicode/utf16"
	"unsafe"
)

var (
	wininet    = syscall.NewLazyDLL("wininet.dll")
	k32        = syscall.NewLazyDLL("kernel32.dll")
	queryOpt   = wininet.NewProc("InternetQueryOptionW")
	setOpt     = wininet.NewProc("InternetSetOptionW")
	globalFree = k32.NewProc("GlobalFree")
)

const (
	optRefresh         = 37
	optSettingsChanged = 39
	optPerConnection   = 75

	perFlags   = 1
	perServer  = 2
	perPAC     = 4
	perFlagsUI = 10

	flagDirect = 1
	flagProxy  = 2
	flagPAC    = 4
	flagDetect = 8
)

// perConnOption is INTERNET_PER_CONN_OPTIONW on 64-bit Windows: the union
// holds a FILETIME, so it is eight bytes and starts at offset 8.
type perConnOption struct {
	option uint32
	_      uint32
	value  uintptr
}

type perConnList struct {
	size       uint32
	connection *uint16
	count      uint32
	err        uint32
	options    *perConnOption
}

// wininetBackend covers the LAN connection, which is what Clash and similar
// tools change. Dial-up and VPN connections have settings of their own.
type wininetBackend struct{}

// New returns the Windows backend.
func New() (Backend, error) { return wininetBackend{}, nil }

func takeString(p uintptr) string {
	if p == 0 {
		return ""
	}
	defer globalFree.Call(p)
	ptr := *(**uint16)(unsafe.Pointer(&p))
	n := 0
	for *(*uint16)(unsafe.Add(unsafe.Pointer(ptr), n*2)) != 0 {
		n++
	}
	return string(utf16.Decode(unsafe.Slice(ptr, n)))
}

func query() (flags uint32, server, pac string, err error) {
	opts := [3]perConnOption{{option: perFlagsUI}, {option: perServer}, {option: perPAC}}
	l := perConnList{count: 3, options: &opts[0]}
	l.size = uint32(unsafe.Sizeof(l))
	size := l.size
	r, _, e := queryOpt.Call(0, optPerConnection, uintptr(unsafe.Pointer(&l)), uintptr(unsafe.Pointer(&size)))
	if r == 0 {
		return 0, "", "", fmt.Errorf("InternetQueryOption: %w", e)
	}
	return uint32(opts[0].value), takeString(opts[1].value), takeString(opts[2].value), nil
}

// Get exposes three entries. "server" keeps WinINet's whole string, which may
// name a different proxy per scheme.
func (wininetBackend) Get() (State, error) {
	flags, server, pac, err := query()
	if err != nil {
		return nil, err
	}
	return State{
		"lan/server": {On: flags&flagProxy != 0, Value: server, Scheme: scheme(server)},
		"lan/pac":    {On: flags&flagPAC != 0, Value: pac, Scheme: "pac"},
		"lan/detect": {On: flags&flagDetect != 0, Scheme: "detect"},
	}, nil
}

func scheme(server string) string {
	if strings.HasPrefix(strings.ToLower(server), "socks=") {
		return "socks5"
	}
	return "http"
}

func (b wininetBackend) Set(s State) error {
	cur, err := b.Get()
	if err != nil {
		return err
	}
	for k, e := range s {
		cur[k] = e
	}
	flags := uint32(flagDirect)
	for k, f := range map[string]uint32{"lan/server": flagProxy, "lan/pac": flagPAC, "lan/detect": flagDetect} {
		if cur[k].On {
			flags |= f
		}
	}
	server, err := syscall.UTF16PtrFromString(cur["lan/server"].Value)
	if err != nil {
		return err
	}
	pac, err := syscall.UTF16PtrFromString(cur["lan/pac"].Value)
	if err != nil {
		return err
	}
	opts := [3]perConnOption{
		{option: perFlags, value: uintptr(flags)},
		{option: perServer, value: uintptr(unsafe.Pointer(server))},
		{option: perPAC, value: uintptr(unsafe.Pointer(pac))},
	}
	l := perConnList{count: 3, options: &opts[0]}
	l.size = uint32(unsafe.Sizeof(l))
	r, _, e := setOpt.Call(0, optPerConnection, uintptr(unsafe.Pointer(&l)), uintptr(l.size))
	runtime.KeepAlive(server)
	runtime.KeepAlive(pac)
	if r == 0 {
		return fmt.Errorf("InternetSetOption: %w", e)
	}
	setOpt.Call(0, optSettingsChanged, 0, 0)
	setOpt.Call(0, optRefresh, 0, 0)
	return nil
}

const runKey = `HKCU\Software\Microsoft\Windows\CurrentVersion\Run`

// InstallLogin registers a check that runs at every login.
func InstallLogin(exe string) error {
	return reg("add", runKey, "/v", "midhop-recover", "/t", "REG_SZ", "/d", `"`+exe+`" recover`, "/f")
}

// RemoveLogin undoes InstallLogin.
func RemoveLogin() error {
	if exec.Command("reg", "query", runKey, "/v", "midhop-recover").Run() != nil {
		return nil
	}
	return reg("delete", runKey, "/v", "midhop-recover", "/f")
}

func reg(args ...string) error {
	if out, err := exec.Command("reg", args...).CombinedOutput(); err != nil {
		return fmt.Errorf("reg %s: %w: %s", args[0], err, out)
	}
	return nil
}
