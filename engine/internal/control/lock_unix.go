//go:build !windows

package control

import (
	"errors"
	"net"
	"os"
	"path/filepath"
	"syscall"
	"time"
)

// Lock makes this the only engine of the data directory until the process
// ends. An engine that is on its way out keeps the lock until the system proxy
// is given back and the port is free, so this waits for it. It returns
// ErrRunning at once if the other one still answers.
func Lock(dir string, wait time.Duration) (release func(), err error) {
	f, err := os.OpenFile(filepath.Join(dir, "engine.lock"), os.O_CREATE|os.O_RDWR, 0o600)
	if err != nil {
		return nil, err
	}
	for end := time.Now().Add(wait); ; time.Sleep(50 * time.Millisecond) {
		err := syscall.Flock(int(f.Fd()), syscall.LOCK_EX|syscall.LOCK_NB)
		if err == nil {
			return func() { f.Close() }, nil
		}
		if errors.Is(err, syscall.EINTR) {
			continue
		}
		if !errors.Is(err, syscall.EWOULDBLOCK) {
			f.Close()
			return nil, err
		}
		if c, err := net.DialTimeout("unix", Path(dir), time.Second); err == nil {
			c.Close()
			f.Close()
			return nil, ErrRunning
		}
		if time.Now().After(end) {
			f.Close()
			return nil, errors.New("the previous engine does not end")
		}
	}
}
