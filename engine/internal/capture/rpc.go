package capture

import (
	"bufio"
	"bytes"
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"io"
	"net/url"
	"strconv"
	"strings"

	"midhop/internal/content"
)

// gRPC-Web and the streams of Connect put how a call ended into the last
// frame of the body, because browsers do not show trailers to a page. A frame
// is a byte of flags, four of length, and the content.

const (
	unpackLimit = 32 << 20 // how much of a body is unpacked to get to its last frame
	unpackLeast = 1 << 20  // and of a small one, which may otherwise
	unpackTimes = 50       // grow to this many times its size
	endLimit    = 1 << 20  // of that frame, before and after its own compression
)

// Call is how a call ended if only the body tells. The codes of Connect are
// those of gRPC by another name.
type Call struct {
	Code    int    `json:"code"` // 0 if it went well
	Message string `json:"message,omitempty"`
}

var connectCodes = map[string]int{
	"canceled": 1, "unknown": 2, "invalid_argument": 3, "deadline_exceeded": 4, "not_found": 5, "already_exists": 6,
	"permission_denied": 7, "resource_exhausted": 8, "failed_precondition": 9, "aborted": 10, "out_of_range": 11,
	"unimplemented": 12, "internal": 13, "unavailable": 14, "data_loss": 15, "unauthenticated": 16,
}

// callIn finds out how a call of gRPC-Web or Connect ended. It returns nil for
// anything else, and if the header tells or the body does not.
func (r *Record) callIn(stored io.Reader) *Call {
	if HeaderValue(r.RespHeader, "Grpc-Status") != "" || HeaderValue(r.RespTrail, "Grpc-Status") != "" {
		return nil
	}
	typ := mediaType(r.RespHeader)
	web, stream := strings.HasPrefix(typ, "application/grpc-web"), strings.HasPrefix(typ, "application/connect+")
	unary := typ == "application/json" && r.Status >= 400 && r.asksConnect()
	if !web && !stream && !unary {
		return nil
	}
	body := r.unpacked(stored)
	if body == nil {
		return nil
	}
	if body != stored {
		// Little data can stand for a lot, and the writer waits for this.
		body = io.LimitReader(body, min(unpackLimit, max(unpackLeast, unpackTimes*r.Resp.Stored)))
	}
	switch {
	case unary:
		text, err := io.ReadAll(io.LimitReader(body, endLimit))
		if err != nil {
			return nil
		}
		m := parts(text)
		if _, known := connectCodes[plain(m["code"])]; !known {
			return nil // perhaps from a gateway on the way
		}
		return connectError(m)
	case stream:
		m := parts(lastFrame(body, 2, HeaderValue(r.RespHeader, "Connect-Content-Encoding")))
		if m == nil {
			return nil
		}
		if e := m["error"]; e != nil && string(e) != "null" {
			return connectError(parts(e))
		}
		return &Call{}
	}
	if strings.HasPrefix(typ, "application/grpc-web-text") {
		body = io.LimitReader(&pieces{r: body}, unpackLimit)
	}
	trailer := string(lastFrame(body, 0x80, HeaderValue(r.RespHeader, "Grpc-Encoding")))
	code, err := strconv.ParseUint(HeaderValue(trailer, "Grpc-Status"), 10, 16)
	if err != nil {
		return nil
	}
	return &Call{Code: int(code), Message: grpcMessage(trailer)}
}

func grpcMessage(trailer string) string {
	message := HeaderValue(trailer, "Grpc-Message")
	if s, err := url.PathUnescape(message); err == nil { // or it has a stray percent sign
		message = s
	}
	return brief(message)
}

// asksConnect tells the requests of Connect from others that get JSON.
func (r *Record) asksConnect() bool {
	if HeaderValue(r.ReqHeader, "Connect-Protocol-Version") != "" || mediaType(r.ReqHeader) == "application/proto" {
		return true
	}
	_, query, _ := strings.Cut(r.URL, "?")
	return strings.Contains("&"+query+"&", "&connect=v1&")
}

func connectError(m map[string]json.RawMessage) *Call {
	code, ok := connectCodes[plain(m["code"])]
	if !ok {
		code = connectCodes["unknown"]
	}
	return &Call{Code: code, Message: brief(plain(m["message"]))}
}

func mediaType(header string) string {
	typ, _, _ := strings.Cut(HeaderValue(header, "Content-Type"), ";")
	return strings.ToLower(strings.TrimSpace(typ))
}

// lastFrame returns the content of the frame with the flag that marks the end.
// It passes over the others without reading them if the body can do that. It
// returns nil if there is no such frame, or not all of it.
func lastFrame(body io.Reader, end byte, enc string) []byte {
	br := bufio.NewReaderSize(body, 16<<10)
	head := make([]byte, 5)
	for {
		if _, err := io.ReadFull(br, head); err != nil || head[0]&^(end|1) != 0 {
			return nil
		}
		n := int64(binary.BigEndian.Uint32(head[1:]))
		if head[0]&end == 0 {
			if skip(br, body, n) != nil {
				return nil
			}
			continue
		}
		if n > endLimit {
			return nil
		}
		b, err := io.ReadAll(io.LimitReader(br, n))
		if err != nil || int64(len(b)) < n {
			return nil
		}
		if head[0]&1 == 0 || n == 0 {
			return b
		}
		z := content.Decoder(strings.ToLower(enc), bytes.NewReader(b))
		if z == nil {
			return nil
		}
		if b, err = io.ReadAll(io.LimitReader(z, endLimit)); err != nil {
			return nil
		}
		return b
	}
}

// skipper is a reader that can leave something out.
type skipper interface{ skip(n int64) error }

// skip passes over n bytes of br, which reads from body.
func skip(br *bufio.Reader, body io.Reader, n int64) error {
	s, ok := body.(skipper)
	if have := int64(br.Buffered()); ok && n > have {
		br.Reset(body)
		return s.skip(n - have)
	}
	_, err := io.CopyN(io.Discard, br, n)
	return err
}

func (r *bodyReader) skip(n int64) error {
	for ; len(r.ext) > 0; r.ext, r.pos = r.ext[1:], 0 {
		if rest := int64(r.ext[0].Len) - r.pos; n <= rest {
			r.pos += n
			return nil
		} else {
			n -= rest
		}
	}
	return io.ErrUnexpectedEOF
}

// pieces decodes base64 that may have padding in the middle, as servers encode
// each part of a stream by itself.
type pieces struct {
	r    io.Reader
	in   [4096]byte
	out  [3072]byte
	rest []byte // of out
	err  error
}

func (p *pieces) Read(b []byte) (int, error) {
	for len(p.rest) == 0 {
		if p.err != nil {
			return 0, p.err
		}
		var n int
		n, p.err = io.ReadFull(p.r, p.in[:])
		in, done := p.in[:n-n%4], 0
		for len(in) > 0 {
			end := len(in)
			if i := bytes.IndexByte(in, '='); i >= 0 {
				end = (i/4 + 1) * 4
			}
			n, err := base64.StdEncoding.Decode(p.out[done:], in[:end])
			done += n
			if err != nil {
				p.err = err
				break
			}
			in = in[end:]
		}
		p.rest = p.out[:done]
	}
	n := copy(b, p.rest)
	p.rest = p.rest[n:]
	return n, nil
}
