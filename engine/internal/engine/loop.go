package engine

import (
	"bufio"
	"crypto/sha256"
	"errors"
	"net"
	"sync"
	"time"
)

// ErrLoop reports that traffic this engine sent out came back to it.
var ErrLoop = errors.New("proxy loop: the upstream proxy sent this connection back to the engine; check its rules")

// loopGuard recognises the engine's own traffic. A TLS ClientHello carries 32
// random bytes that proxies pass on unchanged, so seeing one again is proof of
// a loop and a burst of ordinary connections never looks like one.
type loopGuard struct {
	mu     sync.Mutex
	hellos map[[32]byte]*bool
	heads  map[[32]byte]int
	block  map[string]time.Time
}

// A loop's front keeps opening tunnels while its tail is being torn down, so
// a looping target is refused for a moment to let the whole chain die.
const blockFor = 3 * time.Second

func (g *loopGuard) refuse(addr string) {
	g.mu.Lock()
	defer g.mu.Unlock()
	if g.block == nil {
		g.block = map[string]time.Time{}
	}
	g.block[addr] = time.Now().Add(blockFor)
}

func (g *loopGuard) refused(addr string) bool {
	g.mu.Lock()
	defer g.mu.Unlock()
	t, ok := g.block[addr]
	if ok && time.Now().After(t) {
		delete(g.block, addr)
		return false
	}
	return ok
}

// helloRandom extracts the random from the start of a TLS stream.
func helloRandom(b []byte) (r [32]byte, ok bool) {
	if len(b) < 43 || b[0] != 0x16 || b[5] != 1 {
		return r, false
	}
	copy(r[:], b[11:43])
	return r, true
}

func (g *loopGuard) sending(r [32]byte) (hit *bool, forget func()) {
	g.mu.Lock()
	defer g.mu.Unlock()
	if g.hellos == nil {
		g.hellos = map[[32]byte]*bool{}
	}
	hit = new(bool)
	g.hellos[r] = hit
	return hit, func() {
		g.mu.Lock()
		delete(g.hellos, r)
		g.mu.Unlock()
	}
}

// returned reports whether an arriving stream starts with a hello we sent.
func (g *loopGuard) returned(br *bufio.Reader) bool {
	b, err := br.Peek(43)
	if err != nil {
		return false
	}
	r, ok := helloRandom(b)
	if !ok {
		return false
	}
	g.mu.Lock()
	defer g.mu.Unlock()
	hit := g.hellos[r]
	if hit != nil {
		*hit = true
	}
	return hit != nil
}

func (g *loopGuard) wasHit(p *bool) bool {
	g.mu.Lock()
	defer g.mu.Unlock()
	return p != nil && *p
}

// maxSameHead bounds identical unanswered cleartext requests that arrived
// through CONNECT. Cleartext HTTP has no unique token, so this one is a limit
// and not a proof.
const maxSameHead = 128

// maxSilent bounds tunnels to one target whose client has not sent a byte. A
// loop can grow through these before any ClientHello exists to recognise.
const maxSilent = 256

func (g *loopGuard) begin(head []byte, limit int) (end func(), err error) {
	k := sha256.Sum256(head)
	g.mu.Lock()
	defer g.mu.Unlock()
	if g.heads == nil {
		g.heads = map[[32]byte]int{}
	}
	if g.heads[k] >= limit {
		return nil, ErrLoop
	}
	g.heads[k]++
	return sync.OnceFunc(func() {
		g.mu.Lock()
		defer g.mu.Unlock()
		if g.heads[k]--; g.heads[k] <= 0 {
			delete(g.heads, k)
		}
	}), nil
}

// helloConn registers the ClientHello as it is first written.
type helloConn struct {
	net.Conn
	g      *loopGuard
	once   sync.Once
	hit    *bool
	forget func()

	// Set during the handshake, see identify.
	asked bool
	sent  string // the subject of the certificate, or empty
}

func (h *helloConn) Write(b []byte) (int, error) {
	h.once.Do(func() {
		if r, ok := helloRandom(b); ok {
			h.hit, h.forget = h.g.sending(r)
		}
	})
	return h.Conn.Write(b)
}

func (h *helloConn) CloseWrite() error {
	if cw, ok := h.Conn.(interface{ CloseWrite() error }); ok {
		return cw.CloseWrite()
	}
	return h.Conn.Close()
}

// noteTunnel registers a hello that is about to be relayed undecrypted.
func (g *loopGuard) noteTunnel(br *bufio.Reader) {
	if b, err := br.Peek(43); err == nil {
		if r, ok := helloRandom(b); ok {
			_, forget := g.sending(r)
			time.AfterFunc(30*time.Second, forget)
		}
	}
}
