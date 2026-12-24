package proc

import (
	"net"
	"net/netip"
	"os"
	"strings"
	"sync"
	"testing"
	"time"
)

func TestBundle(t *testing.T) {
	for exe, want := range map[string][2]string{
		"/usr/bin/curl": {"curl", "/usr/bin/curl"},
		"/Applications/Google Chrome.app/Contents/Frameworks/X.framework/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper": {"Google Chrome", "/Applications/Google Chrome.app"},
		"C:/Program Files/Foo/foo.exe": {"foo.exe", "C:/Program Files/Foo/foo.exe"},
	} {
		if n, d := bundle(exe); n != want[0] || d != want[1] {
			t.Errorf("%s: got %q %q", exe, n, d)
		}
	}
}

func addr(a net.Addr) netip.AddrPort { return a.(*net.TCPAddr).AddrPort() }

func TestFindsThisProcess(t *testing.T) {
	if !supported {
		t.Skip("not supported on this system")
	}
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	var f Finder
	var wg sync.WaitGroup
	for range 50 {
		wg.Go(func() {
			c, err := net.Dial("tcp", ln.Addr().String())
			if err != nil {
				t.Error(err)
				return
			}
			defer c.Close()
			o := f.Find(addr(c.LocalAddr()), addr(c.RemoteAddr()))
			select {
			case <-o.Done():
			case <-time.After(5 * time.Second):
				t.Error("no answer")
				return
			}
			if a := o.App(); a == nil || a.PID != os.Getpid() || strings.TrimSuffix(a.Name, ".exe") != "proc.test" {
				t.Errorf("got %+v, want process %d", a, os.Getpid())
			}
		})
	}
	wg.Wait()
	if o := f.Find(netip.MustParseAddrPort("192.0.2.1:5"), netip.MustParseAddrPort("192.0.2.2:9")); o.App() != nil {
		t.Error("found a program on another machine")
	} else {
		<-o.Done()
	}
}

func BenchmarkOwners(b *testing.B) {
	for b.Loop() {
		owners()
	}
}
