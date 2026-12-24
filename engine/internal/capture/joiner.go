package capture

import (
	"bytes"
	"compress/flate"
	"io"
	"strings"
)

const (
	maxInflated = 16 << 20  // bytes one compressed message may grow to
	maxTotal    = 256 << 20 // bytes all of one side may grow to; reading them takes time
)

// Joiner puts the messages of one side of a WebSocket together from its
// frames, and undoes their compression. Control frames may come between the
// parts of a message; they are not for it.
type Joiner struct {
	First Frame // of the message that is or was open last

	most    int // bytes to keep of a message as it was sent, or 0 for all
	data    []byte
	over    bool // more than that came
	cut     bool // a part is missing, and so perhaps what later ones refer to
	packed  bool
	inflate *inflater
}

// NewJoiner takes the header of the response, which names the compression.
func NewJoiner(header string, client bool) *Joiner {
	j := &Joiner{}
	if ext := HeaderValue(header, "Sec-WebSocket-Extensions"); strings.Contains(ext, "permessage-deflate") {
		side := "server"
		if client {
			side = "client"
		}
		j.inflate = &inflater{forget: strings.Contains(ext, side+"_no_context_takeover"), each: maxInflated, all: maxTotal}
	}
	return j
}

// Begin starts a frame.
func (j *Joiner) Begin(f Frame) {
	if f.Op != 0 {
		j.First, j.data, j.over, j.packed = f, nil, false, f.RSV&4 != 0
	}
}

// Write adds a piece of the content of the frame.
func (j *Joiner) Write(p []byte) {
	if room := j.most - len(j.data); j.most > 0 && len(p) > room {
		p, j.over = p[:room], true
	}
	j.data = append(j.data, p...)
}

// Cut tells that the rest of the frame is not known.
func (j *Joiner) Cut() { j.cut = true }

// End ends the frame, and returns the message if this was its last one.
func (j *Joiner) End(f Frame) (data []byte, ok bool) {
	if !f.Fin {
		return nil, false
	}
	data, j.data = j.data, nil
	if j.packed && j.inflate != nil && !j.cut {
		if j.over {
			j.inflate.broken = true
		}
		data = j.inflate.message(data)
	}
	return data, true
}

// inflater undoes permessage-deflate (RFC 7692). Messages may refer back to
// the ones before them.
type inflater struct {
	forget    bool
	each, all int // how much to unpack of one message, and of all
	window    []byte
	total     int
	broken    bool
}

func (z *inflater) message(b []byte) []byte {
	if z.broken {
		return b
	}
	// The sender leaves out the end of the block; the second block ends the
	// stream for the reader.
	src := io.MultiReader(bytes.NewReader(b), strings.NewReader("\x00\x00\xff\xff\x01\x00\x00\xff\xff"))
	out, err := io.ReadAll(io.LimitReader(flate.NewReaderDict(src, z.window), int64(z.each)+1))
	if z.total += len(out); err != nil || len(out) > z.each || z.total > z.all {
		z.broken = true // what follows may depend on this
		return b
	}
	if !z.forget {
		z.window = append(z.window, out...)
		z.window = bytes.Clone(z.window[max(0, len(z.window)-32<<10):])
	}
	return out
}
