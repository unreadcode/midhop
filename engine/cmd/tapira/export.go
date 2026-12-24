package main

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"os/signal"
	"path/filepath"
	"strconv"
	"strings"
	"text/tabwriter"
	"unicode"
	"unicode/utf8"

	"tapira/internal/control"
	"tapira/internal/home"
)

const listAbout = `Usage: tapira ls [flags] [ID ...] [session]

Lists captured requests of a session directory, or of the latest session.
All conditions must hold. Requests that are still running are not listed.
`

func list(args []string) (int, error) {
	var p pick
	fs := flag.NewFlagSet("ls", flag.ContinueOnError)
	p.flags(fs)
	asJSON := fs.Bool("json", false, "print one JSON object per line")
	if err := p.parse(fs, listAbout, args); err != nil {
		return usageCode(err), err
	}
	s, err := p.open()
	if err != nil {
		return 1, err
	}
	rs, err := p.from(s, false)
	if err != nil {
		return 1, err
	}
	if *asJSON {
		w := bufio.NewWriter(os.Stdout)
		enc := json.NewEncoder(w)
		enc.SetEscapeHTML(false)
		for i := range rs {
			if err := enc.Encode(&rs[i]); err != nil {
				return 1, err
			}
		}
		return 0, w.Flush()
	}
	w := tabwriter.NewWriter(os.Stdout, 0, 4, 2, ' ', 0)
	fmt.Fprintln(w, "ID\tKIND\tSTATUS\tMETHOD\tPROTO\tREQ\tRESP\tTTFB\tTIME\tURL")
	for _, r := range rs {
		fmt.Fprintf(w, "%d\t%s\t%d\t%s\t%s\t%d\t%d\t%.1fms\t%.1fms\t%s\n", r.ID, r.Kind, r.Status, printable(r.Method), printable(r.Proto),
			r.ReqSize, r.RespSize, float64(r.FirstByte)/1000, float64(r.Duration)/1000, strings.TrimSpace(printable(r.URL)+"  "+printable(r.Op)))
		if r.Error != "" {
			fmt.Fprintf(w, "\t\t\t\t\t\t\t\t\t  %s\n", printable(r.Error))
		}
		if r.Fault == "" && r.GRPC == 0 {
			continue
		}
		full, _, err := s.Get(r.ID) // the summary has only the first error
		if err != nil {
			return 1, err
		}
		if full.Fault != nil {
			for _, e := range full.Fault.Errors {
				fmt.Fprintf(w, "\t\t\t\t\t\t\t\t\t  %s: %q\n", full.Fault.Kind, e.Message) // the server chose it
			}
		}
		if r.GRPC != 0 {
			fmt.Fprintf(w, "\t\t\t\t\t\t\t\t\t  gRPC %d: %q\n", r.GRPC, full.GRPCMessage())
		}
	}
	return 0, w.Flush()
}

// printable quotes a text that could steer the terminal, because the other side
// chose it.
func printable(s string) string {
	if utf8.ValidString(s) && !strings.ContainsFunc(s, func(r rune) bool { return !unicode.IsPrint(r) }) {
		return s
	}
	return strconv.Quote(s)
}

// usageCode is 2 for a mistake on the command line, and 0 for a call for help.
func usageCode(err error) int {
	if errors.Is(err, flag.ErrHelp) {
		return 0
	}
	return 2
}

const exportAbout = `Usage: tapira export [-o file.har] [flags] [ID ...] [session]

Writes captured requests of a session directory, or of the latest session, as
HAR 1.2, to standard output unless -o names a file. All conditions must hold.
Tunnels, failed handshakes and requests that are still running are left out.
The exit code is 1 if no request matches, and 2 for a mistake in the flags.
`

func export(args []string) (int, error) {
	var p pick
	fs := flag.NewFlagSet("export", flag.ContinueOnError)
	out := ""
	once(fs, "o", "write to this `file`, readable only by you; - is standard output", func(v string) error { out = v; return nil })
	force := fs.Bool("force", false, "replace the file if it exists")
	redact := fs.Bool("redact", false, "replace the values of Authorization, Proxy-Authorization, Cookie, Set-Cookie and X-Api-Key; bodies and addresses are not searched for secrets")
	p.flags(fs)
	if err := p.parse(fs, exportAbout, args); err != nil {
		return usageCode(err), err
	}
	if out == "" && isTerminal(os.Stdout) {
		return 2, errors.New(`name a file with "-o file.har", or use "-o -" to print to the terminal`)
	}
	toFile := out != "" && out != "-"
	if toFile {
		if err := vacant(out, *force); err != nil {
			return 1, err
		}
	}
	s, err := p.open()
	if err != nil {
		return 1, err
	}
	rs, err := p.from(s, true)
	if err != nil {
		return 1, err
	}
	if len(rs) == 0 {
		return 1, errors.New("no request matches, nothing written")
	}
	ids := make([]int64, len(rs))
	for i, r := range rs {
		ids[i] = r.ID
	}
	var done control.HARReport
	write := func(w io.Writer) (err error) {
		if done, err = control.WriteHAR(w, s, ids, *redact); err == nil && done.Lost > 0 {
			err = fmt.Errorf("%d of %d requests could not be read; the session was changed meanwhile", done.Lost, len(ids))
		}
		return err
	}
	if toFile {
		err = writePrivate(out, *force, write)
	} else {
		err = write(os.Stdout)
	}
	if err != nil {
		return 1, err
	}
	fmt.Fprintln(os.Stderr, "tapira:", exported(done, out, *redact))
	return 0, nil
}

func exported(r control.HARReport, out string, redact bool) string {
	text := fmt.Sprintf("wrote %d requests", r.Written)
	if r.Written == 1 {
		text = "wrote 1 request"
	}
	if out != "" && out != "-" {
		text += " to " + out
	}
	if r.Partial > 0 {
		text += fmt.Sprintf(" (%d with content that was not kept completely)", r.Partial)
	}
	if redact {
		return text + "; known headers with cookies and tokens are redacted, bodies and addresses are not"
	}
	return text + "; cookies and tokens are in it"
}

// isTerminal takes any character device for a terminal, except the one that
// swallows everything.
func isTerminal(f *os.File) bool {
	fi, err := f.Stat()
	if err != nil || fi.Mode()&os.ModeCharDevice == 0 {
		return false
	}
	null, err := os.Stat(os.DevNull)
	return err != nil || !os.SameFile(fi, null)
}

// vacant reports why a file cannot be written to path.
func vacant(path string, force bool) error {
	if fi, err := os.Stat(path); err == nil && !fi.Mode().IsRegular() {
		return fmt.Errorf("%s is not a file", path)
	}
	if _, err := os.Lstat(path); err == nil && !force {
		return fmt.Errorf("%s exists; use --force to replace it", path)
	} else if err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
	}
	return nil
}

// writePrivate gives the file its name only once it is complete. Nothing is
// left of it otherwise, also after Ctrl-C.
func writePrivate(path string, force bool, write func(io.Writer) error) error {
	ctx, stop := signal.NotifyContext(context.Background(), stopSignals...)
	defer stop()
	dir := filepath.Dir(path)
	f, err := os.CreateTemp(dir, ".tapira-*") // uses mode 0600
	if err != nil {
		return err
	}
	defer os.Remove(f.Name()) // unless it has got its name
	defer f.Close()
	if err := write(untilDone{ctx, f}); err != nil {
		return err
	}
	if err := f.Sync(); err != nil {
		return err
	}
	if err := f.Close(); err != nil {
		return err
	}
	if err := vacant(path, force); err != nil { // someone else may have been faster
		return err
	}
	if ctx.Err() != nil {
		return errInterrupted
	}
	if err := os.Rename(f.Name(), path); err != nil {
		return err
	}
	home.SyncDir(dir)
	return nil
}

var errInterrupted = errors.New("interrupted, nothing written")

type untilDone struct {
	ctx context.Context
	w   io.Writer
}

func (u untilDone) Write(b []byte) (int, error) {
	if u.ctx.Err() != nil {
		return 0, errInterrupted
	}
	return u.w.Write(b)
}
