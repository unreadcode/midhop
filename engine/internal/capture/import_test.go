package capture

import (
	"bytes"
	"context"
	"io"
	"testing"
	"time"
)

func TestImportWaitsForTheDisk(t *testing.T) {
	lim := DefaultLimits
	lim.Queue, lim.Body = 600<<10, 3<<20
	s, err := Open(t.TempDir(), lim)
	if err != nil {
		t.Fatal(err)
	}
	s.Delay = 2 * time.Millisecond
	body := bytes.Repeat([]byte("0123456789"), 250_000)
	id, err := s.Import(context.Background(), Record{Kind: "http", URL: "http://a.test/"}, body, append(body, body...))
	if err != nil {
		t.Fatal(err)
	}
	if err := s.Close(); err != nil {
		t.Fatal(err)
	}
	list, err := Read(s.Dir)
	if err != nil || len(list) != 1 || list[0].ID != id {
		t.Fatal(err, list)
	}
	r := list[0]
	if r.Req.Stored != int64(len(body)) || r.Req.Truncated != "" || r.Resp.Stored != lim.Body || r.Resp.Size != int64(2*len(body)) || r.Resp.Truncated != "limit" {
		t.Errorf("%+v %+v", r.Req, r.Resp)
	}
	f := r.Req.Open(s.Dir)
	defer f.Close()
	if b, err := io.ReadAll(f); err != nil || !bytes.Equal(b, body) {
		t.Error(err, len(b))
	}
	if _, err := s.Import(context.Background(), Record{}, body, nil); err != errShut {
		t.Error(err)
	}
}
