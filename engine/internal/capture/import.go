package capture

import (
	"context"
	"errors"
	"time"
)

var errShut = errors.New("the session is closed")

// Import adds a finished record that comes from elsewhere, and returns its
// ID. Its bodies must not change any more. Other than captured ones they wait
// for the disk, and leave half of the queue to the traffic.
func (s *Store) Import(ctx context.Context, r Record, req, resp []byte) (int64, error) {
	t := &Tx{s: s, r: r, ended: true}
	for i, body := range [][]byte{req, resp} {
		b := &t.r.Req
		if i == 1 {
			b = &t.r.Resp
		}
		b.Extents, b.Stored, b.Plain = nil, 0, len(body) > 0
		if len(body) > 0 {
			b.Size = int64(len(body))
		}
		if b.Size > s.lim.Body && len(body) > 0 {
			b.Truncated = "limit"
		}
	}
	sl := new(slot)
	sl.state.Store(&state{tx: t})
	s.recMu.Lock()
	s.slots = append(s.slots, sl)
	t.r.ID = int64(len(s.slots))
	s.recMu.Unlock()
	s.version.Add(1)
	id := t.r.ID
	// Once it is in the list it has to be ended, whatever happens.
	defer s.finish(t)
	for i, body := range [][]byte{req, resp} {
		body = body[:min(int64(len(body)), s.lim.Body)]
		for len(body) > 0 {
			n := min(len(body), 256<<10)
			it := item{tx: t, resp: i == 1, at: r.FirstByte, data: body[:n]}
			if err := s.offerSlowly(ctx, it); err != nil {
				t.mu.Lock()
				t.r.Req.Truncated, t.r.Resp.Truncated = "queue", "queue"
				t.mu.Unlock()
				return id, err
			}
			body = body[n:]
		}
	}
	return id, nil
}

func (s *Store) offerSlowly(ctx context.Context, it item) error {
	n := int64(len(it.data))
	for {
		if len(s.ch) < cap(s.ch)/2 && s.queued.Load()+n <= max(s.lim.Queue/2, n) {
			s.queued.Add(n)
			if s.offer(it) {
				return nil
			}
			s.queued.Add(-n)
		}
		s.mu.RLock()
		shut := s.shut
		s.mu.RUnlock()
		if shut {
			return errShut
		}
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(time.Millisecond):
		}
	}
}
