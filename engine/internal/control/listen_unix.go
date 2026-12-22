//go:build !windows

package control

import (
	"errors"
	"io/fs"
	"net"
	"os"
	"time"
)

// ErrRunning reports that another engine already serves this data directory.
var ErrRunning = errors.New("another engine is already running")

// Listen opens the socket. Only the current user can reach it, because the
// data directory and the socket itself are closed to everyone else.
func Listen(dir string) (net.Listener, error) {
	p := Path(dir)
	if c, err := net.DialTimeout("unix", p, time.Second); err == nil {
		c.Close()
		return nil, ErrRunning
	}
	if err := os.Chmod(dir, 0o700); err != nil {
		return nil, err
	}
	if err := os.Remove(p); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return nil, err
	}
	ln, err := net.Listen("unix", p)
	if err != nil {
		return nil, err
	}
	if err := os.Chmod(p, 0o600); err != nil {
		ln.Close()
		return nil, err
	}
	return ln, nil
}
