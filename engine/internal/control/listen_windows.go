package control

import (
	"errors"
	"net"
	"time"
)

// ErrRunning reports that another engine already serves this data directory.
var ErrRunning = errors.New("another engine is already running")

// Lock comes with the channel, see Listen.
func Lock(string, time.Duration) (func(), error) { return func() {}, nil }

// Listen is not available yet: the channel for Windows is chosen by check C0
// in docs/architecture.md.
func Listen(string) (net.Listener, error) { return nil, errors.ErrUnsupported }
