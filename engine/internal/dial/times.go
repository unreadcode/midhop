package dial

import (
	"context"
	"errors"
	"io"
	"net"
	"net/http/httptrace"
	"sync/atomic"
	"time"
)

// shortest is what a step takes at least. The clock of Windows may not move
// during a short one, which would then look as if it had not been needed.
const shortest = time.Microsecond

// Times tells how long the steps to a new connection took. A step that was
// not needed has none.
type Times struct {
	Start   time.Time
	DNS     time.Duration // only of a direct dial; an upstream asks by itself
	Connect time.Duration // to the server or the upstream
	Tunnel  time.Duration // until the upstream agreed to pass everything on
	TLS     time.Duration
}

func (t *Times) connect(ctx context.Context, nd *net.Dialer, addr string, direct bool) (net.Conn, error) {
	from := time.Now()
	var asked, told atomic.Int64 // when, counted from the start
	if direct {
		ctx = httptrace.WithClientTrace(ctx, &httptrace.ClientTrace{
			DNSStart: func(httptrace.DNSStartInfo) { asked.CompareAndSwap(0, max(int64(time.Since(from)), 1)) },
			DNSDone:  func(httptrace.DNSDoneInfo) { told.Store(int64(time.Since(from))) },
		})
	}
	c, err := nd.DialContext(ctx, "tcp", addr)
	all := time.Since(from)
	if a := asked.Load(); a > 0 {
		end := told.Load()
		if end == 0 {
			end = int64(all) // it never came to an end
		}
		t.DNS = max(time.Duration(end-a), shortest)
	}
	if unknown := (*net.DNSError)(nil); !errors.As(err, &unknown) {
		t.Connect = max(all-t.DNS, shortest)
	}
	return c, err
}

// Error is why there is no connection.
type Error struct {
	Err   error
	Times Times
}

func (e *Error) Error() string { return e.Err.Error() }
func (e *Error) Unwrap() error { return e.Err }

// Conn is a connection that knows how it came about.
type Conn struct {
	net.Conn
	times Times
	taken atomic.Bool
}

// Secured adds what the TLS handshake took. It must come before Take.
func (c *Conn) Secured(d time.Duration) { c.times.TLS = max(d, shortest) }

// Times returns the steps.
func (c *Conn) Times() Times { return c.times }

// Take returns the steps to the first who asks: the request that the
// connection was made for. All others use it again.
func (c *Conn) Take() (Times, bool) {
	return c.times, c.taken.CompareAndSwap(false, true)
}

// ReadFrom and WriteTo let the system copy by itself where it can.
func (c *Conn) ReadFrom(r io.Reader) (int64, error) { return io.Copy(c.Conn, r) }
func (c *Conn) WriteTo(w io.Writer) (int64, error)  { return io.Copy(w, c.Conn) }

// CloseWrite ends one direction, or both if the connection has no such thing.
func (c *Conn) CloseWrite() error {
	if cw, ok := c.Conn.(interface{ CloseWrite() error }); ok {
		return cw.CloseWrite()
	}
	return c.Conn.Close()
}
