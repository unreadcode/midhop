// Package content undoes the compression of captured bodies, for viewing and
// searching only. Nothing on the way of the traffic uses it.
package content

import (
	"bufio"
	"bytes"
	"compress/flate"
	"compress/gzip"
	"compress/zlib"
	"errors"
	"io"

	"github.com/andybalholm/brotli"
	"github.com/klauspost/compress/zstd"
)

// Decoder undoes a content encoding. It returns nil if the encoding is unknown or the data does not match.
func Decoder(enc string, r io.Reader) io.Reader {
	switch enc {
	case "gzip", "x-gzip":
		if z, err := gzip.NewReader(r); err == nil {
			return z
		}
	case "br":
		// The format has no signature, so try it.
		br := bufio.NewReader(brotli.NewReader(r))
		if _, err := br.Peek(1); err == nil || errors.Is(err, io.EOF) {
			return br
		}
	case "zstd":
		br := bufio.NewReader(r)
		if h, err := br.Peek(4); err != nil || !bytes.Equal(h, []byte{0x28, 0xb5, 0x2f, 0xfd}) {
			return nil
		}
		// One goroutine less to end, and a bound for what a header may claim.
		z, err := zstd.NewReader(br, zstd.WithDecoderConcurrency(1), zstd.WithDecoderMaxWindow(128<<20), zstd.WithDecoderLowmem(true))
		if err == nil {
			return z
		}
	case "deflate": // zlib by the standard, raw from some servers
		br := bufio.NewReader(r)
		if h, err := br.Peek(2); err == nil && h[0]&15 == 8 && (int(h[0])<<8|int(h[1]))%31 == 0 {
			if z, err := zlib.NewReader(br); err == nil {
				return z
			}
			return nil
		}
		return flate.NewReader(br)
	}
	return nil
}
