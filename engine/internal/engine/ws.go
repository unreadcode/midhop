package engine

import (
	"encoding/binary"
	"io"

	"midhop/internal/capture"
)

// wsTap follows WebSocket frames as bytes pass by. It never alters or delays
// them. Payloads are stored unmasked, frame after frame.
type wsTap struct {
	tx     *capture.Tx
	client bool
	body   io.Writer

	hdr  []byte
	left int64
	mask [4]byte
	has  bool
	pos  int
}

func (w *wsTap) Write(p []byte) (int, error) {
	n := len(p)
	for len(p) > 0 {
		if w.left > 0 {
			k := int(min(int64(len(p)), w.left))
			part := p[:k]
			if w.has {
				part = append([]byte(nil), part...)
				for i := range part {
					part[i] ^= w.mask[(w.pos+i)&3]
				}
				w.pos = (w.pos + k) & 3
			}
			_, _ = w.body.Write(part)
			w.left -= int64(k)
			p = p[k:]
			continue
		}
		w.hdr = append(w.hdr, p[0])
		p = p[1:]
		if len(w.hdr) < 2 {
			continue
		}
		need, l := 2, int64(w.hdr[1]&0x7f)
		switch l {
		case 126:
			need += 2
		case 127:
			need += 8
		}
		ext := need
		masked := w.hdr[1]&0x80 != 0
		if masked {
			need += 4
		}
		if len(w.hdr) < need {
			continue
		}
		switch l {
		case 126:
			l = int64(binary.BigEndian.Uint16(w.hdr[2:]))
		case 127:
			l = int64(binary.BigEndian.Uint64(w.hdr[2:]) & (1<<63 - 1))
		}
		if w.has = masked; masked {
			copy(w.mask[:], w.hdr[ext:need])
		}
		w.tx.AddFrame(capture.Frame{Client: w.client, Fin: w.hdr[0]&0x80 != 0, RSV: w.hdr[0] >> 4 & 7, Op: w.hdr[0] & 15, Len: l})
		w.left, w.pos, w.hdr = l, 0, w.hdr[:0]
	}
	return n, nil
}
