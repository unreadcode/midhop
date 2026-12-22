// Command shunt is the headless capture engine (Sprint 0).
package main

import (
	"bufio"
	"context"
	"crypto/x509"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"strconv"
	"strings"
	"text/tabwriter"
	"time"

	"shunt/internal/ca"
	"shunt/internal/capture"
	"shunt/internal/dial"
	"shunt/internal/engine"
	"shunt/internal/home"
	"shunt/internal/runenv"
	"shunt/internal/sysproxy"
)

const usage = `Usage:
  shunt run [flags] -- command [args]   capture one program, system settings untouched
  shunt serve [flags]                   run the proxy; --system-proxy takes over the system proxy
  shunt ls [session]                    list captured requests of the latest session
  shunt show ID [session]               print one captured request
  shunt ca info|install|uninstall       manage the local root certificate
  shunt status                          show the system proxy and any pending takeover
  shunt recover                         give back the system proxy after a crash
  shunt login install|uninstall         run "recover" at every login

Run "shunt serve -h" for flags.
`

func main() {
	if len(os.Args) < 2 {
		fmt.Fprint(os.Stderr, usage)
		os.Exit(2)
	}
	code, err := 0, error(nil)
	args := os.Args[2:]
	switch os.Args[1] {
	case "run":
		code, err = run(args)
	case "serve":
		err = serve(args)
	case "guardian":
		err = guardian(args)
	case "ls":
		err = list(args)
	case "show":
		err = show(args)
	case "ca":
		err = caCmd(args)
	case "status":
		err = status()
	case "recover":
		err = recoverCmd()
	case "login":
		err = login(args)
	default:
		fmt.Fprint(os.Stderr, usage)
		code = 2
	}
	if err != nil {
		if errors.Is(err, flag.ErrHelp) {
			os.Exit(0)
		}
		fmt.Fprintln(os.Stderr, "shunt:", err)
		if code == 0 {
			code = 1
		}
	}
	os.Exit(code)
}

type options struct {
	listen, upstream, upstreamCA, passthrough string
	lan, system                               bool
}

func parse(name string, args []string) (options, []string, error) {
	var o options
	fs := flag.NewFlagSet(name, flag.ContinueOnError)
	def := "127.0.0.1:9080"
	if name == "run" {
		def = "127.0.0.1:0"
	}
	fs.StringVar(&o.listen, "listen", def, "address to listen on")
	fs.StringVar(&o.upstream, "upstream", "auto", "auto, direct, http://host:port or socks5://host:port")
	fs.StringVar(&o.upstreamCA, "upstream-ca", "", "PEM file with extra roots for servers")
	fs.StringVar(&o.passthrough, "passthrough", "", "comma-separated hosts to tunnel without decrypting")
	fs.BoolVar(&o.lan, "lan", false, "allow listening on a non-loopback address")
	if name == "serve" {
		fs.BoolVar(&o.system, "system-proxy", false, "take over the system proxy while running")
	}
	if err := fs.Parse(args); err != nil {
		return o, nil, err
	}
	h, _, ok := strings.Cut(o.listen, ":")
	if !ok || (!o.lan && !dial.IsLoopback(h)) {
		return o, nil, fmt.Errorf("refusing to listen on %q without --lan", o.listen)
	}
	return o, fs.Args(), nil
}

// start builds an engine. cur is the system proxy in effect before any change.
func start(o options, dir string, cur sysproxy.State) (*engine.Engine, error) {
	up, bypass := o.upstream, []string(nil)
	if up == "auto" {
		var err error
		if env := runenv.Upstream(); env != "" && !o.system {
			up, bypass = env, runenv.NoProxy()
		} else if up, err = sysproxy.Upstream(cur); err != nil {
			return nil, err
		}
	}
	u, err := dial.Parse(up)
	if err != nil {
		return nil, err
	}
	root, err := ca.Load(dir)
	if err != nil {
		return nil, err
	}
	var pool *x509.CertPool
	if o.upstreamCA != "" {
		b, err := os.ReadFile(o.upstreamCA)
		if err != nil {
			return nil, err
		}
		if pool, err = x509.SystemCertPool(); err != nil {
			return nil, err
		}
		if !pool.AppendCertsFromPEM(b) {
			return nil, fmt.Errorf("%s holds no certificate", o.upstreamCA)
		}
	}
	store, err := capture.Open(filepath.Join(dir, "sessions"), capture.DefaultLimits)
	if err != nil {
		return nil, err
	}
	e := &engine.Engine{
		CA: root, Dialer: &dial.Dialer{Upstream: u, Bypass: bypass}, Store: store, Roots: pool,
		Passthrough: strings.FieldsFunc(o.passthrough, func(r rune) bool { return r == ',' }),
		Log:         log.New(os.Stderr, "shunt: ", log.Ltime),
	}
	if err := e.Listen(o.listen); err != nil {
		store.Close()
		return nil, err
	}
	desc := "direct"
	if u != nil {
		desc = u.Redacted()
	}
	fmt.Fprintf(os.Stderr, "shunt: listening on %s, upstream %s\n", e.Addr(), desc)
	if err := e.CheckLoop(context.Background()); err != nil {
		e.Close()
		store.Close()
		return nil, err
	}
	return e, nil
}

func systemState() sysproxy.State {
	b, err := sysproxy.New()
	if err != nil {
		return nil
	}
	s, _ := sysproxy.Active(b, "")
	return s
}

func run(args []string) (int, error) {
	o, rest, err := parse("run", args)
	if err != nil {
		return 2, err
	}
	if len(rest) == 0 {
		return 2, errors.New("nothing to run; use: shunt run -- command")
	}
	dir, err := home.Dir()
	if err != nil {
		return 1, err
	}
	e, err := start(o, dir, systemState())
	if err != nil {
		return 1, err
	}
	defer e.Store.Close()
	defer e.Close()
	tmp, err := os.MkdirTemp(dir, "run-")
	if err != nil {
		return 1, err
	}
	defer os.RemoveAll(tmp)
	env, err := runenv.Build(tmp, e.ClientAddr(), e.CA.PEM())
	if err != nil {
		return 1, err
	}
	c := exec.Command(rest[0], rest[1:]...)
	c.Env = env
	c.Stdin, c.Stdout, c.Stderr = os.Stdin, os.Stdout, os.Stderr
	sig := make(chan os.Signal, 4)
	signal.Notify(sig, stopSignals...)
	defer signal.Stop(sig)
	if err := c.Start(); err != nil {
		return 127, err
	}
	go func() {
		for s := range sig {
			if s != os.Interrupt { // the terminal already sent Ctrl-C to the child
				_ = c.Process.Signal(s)
			}
		}
	}()
	err = c.Wait()
	var ee *exec.ExitError
	if err != nil && !errors.As(err, &ee) {
		return 1, err
	}
	return exitCode(c.ProcessState), nil
}

func serve(args []string) error {
	o, _, err := parse("serve", args)
	if err != nil {
		return err
	}
	dir, err := home.Dir()
	if err != nil {
		return err
	}
	var backend sysproxy.Backend
	var cur sysproxy.State
	if o.system {
		if backend, err = sysproxy.New(); err != nil {
			return err
		}
		stale := ""
		if j, err := sysproxy.Load(dir); err == nil && j != nil {
			stale = j.Addr
		}
		if notes, err := sysproxy.Recover(backend, dir); err != nil {
			return fmt.Errorf("recover the previous takeover first: %w", err)
		} else {
			printNotes(notes)
		}
		if j, err := sysproxy.Load(dir); err != nil {
			return err
		} else if j != nil {
			return fmt.Errorf("another engine at %s already manages the system proxy", j.Addr)
		}
		if cur, err = sysproxy.Active(backend, stale); err != nil {
			return err
		}
	} else {
		cur = systemState()
	}
	e, err := start(o, dir, cur)
	if err != nil {
		return err
	}
	defer e.Store.Close()
	defer e.Close()

	sig := make(chan os.Signal, 4)
	signal.Notify(sig, stopSignals...)
	if !o.system {
		<-sig
		return nil
	}

	g, err := startGuardian(dir, e.ID)
	if err != nil {
		return fmt.Errorf("start guardian: %w", err)
	}
	if err := sysproxy.Take(backend, dir, e.ID, e.ClientAddr()); err != nil {
		return err
	}
	fmt.Fprintln(os.Stderr, "shunt: system proxy taken over")
	defer func() {
		notes, err := sysproxy.Rollback(backend, dir, e.ID)
		printNotes(notes)
		if err != nil {
			fmt.Fprintln(os.Stderr, "shunt: rollback failed, the guardian will retry:", err)
		}
	}()
	tick := time.NewTicker(2 * time.Second)
	defer tick.Stop()
	watch, lost := sysproxy.NewWatch(backend), false
	for {
		select {
		case <-sig:
			return nil
		case <-g:
			if g, err = startGuardian(dir, e.ID); err != nil {
				return fmt.Errorf("guardian died and could not be restarted: %w", err)
			}
			fmt.Fprintln(os.Stderr, "shunt: guardian restarted")
		case <-tick.C:
			if lost {
				continue
			}
			j, _ := sysproxy.Load(dir)
			if j != nil && watch.Lost(j.Ours, time.Now()) {
				lost = true
				fmt.Fprintln(os.Stderr, "shunt: another program changed the system proxy. Not fighting over it. "+
					"Turn off that program's \"system proxy guard\" and restart, or use \"shunt run\".")
			}
		}
	}
}

func printNotes(notes []string) {
	for _, n := range notes {
		fmt.Fprintln(os.Stderr, "shunt: system proxy:", n)
	}
}

// startGuardian launches the process that rolls back if this one dies. The
// returned channel closes when the guardian itself exits.
func startGuardian(dir, id string) (<-chan struct{}, error) {
	exe, err := os.Executable()
	if err != nil {
		return nil, err
	}
	c := exec.Command(exe, "guardian", id)
	c.Env = append(os.Environ(), "SHUNT_HOME="+dir)
	detach(c)
	in, err := c.StdinPipe() // never written; closes when this process ends
	if err != nil {
		return nil, err
	}
	out, err := c.StdoutPipe()
	if err != nil {
		return nil, err
	}
	if err := c.Start(); err != nil {
		return nil, err
	}
	if _, err := bufio.NewReader(out).ReadString('\n'); err != nil {
		in.Close()
		return nil, fmt.Errorf("guardian did not report ready: %w", err)
	}
	gone := make(chan struct{})
	go func() { _ = c.Wait(); in.Close(); close(gone) }()
	return gone, nil
}

func guardian(args []string) error {
	if len(args) != 1 {
		return errors.New("guardian is started by the engine")
	}
	signal.Ignore(stopSignals...)
	b, err := sysproxy.New()
	if err != nil {
		return err
	}
	dir, err := home.Dir()
	if err != nil {
		return err
	}
	fmt.Println("ready")
	_, _ = io.Copy(io.Discard, os.Stdin) // returns when the engine is gone
	for i := 0; ; i++ {
		_, err = sysproxy.Rollback(b, dir, args[0])
		if err == nil || i == 20 {
			return err
		}
		time.Sleep(500 * time.Millisecond)
	}
}

func recoverCmd() error {
	b, err := sysproxy.New()
	if err != nil {
		return err
	}
	dir, err := home.Dir()
	if err != nil {
		return err
	}
	// At login the network services may not be ready yet.
	for i := 0; ; i++ {
		notes, err := sysproxy.Recover(b, dir)
		printNotes(notes)
		if err == nil || i == 10 {
			return err
		}
		time.Sleep(time.Second)
	}
}

func status() error {
	b, err := sysproxy.New()
	if err != nil {
		return err
	}
	s, err := b.Get()
	if err != nil {
		return err
	}
	w := tabwriter.NewWriter(os.Stdout, 0, 4, 2, ' ', 0)
	for k, e := range s {
		if e.On {
			fmt.Fprintf(w, "%s\ton\t%s\n", k, e.Value)
		}
	}
	w.Flush()
	dir, err := home.Dir()
	if err != nil {
		return err
	}
	j, err := sysproxy.Load(dir)
	if err != nil {
		return err
	}
	switch {
	case j == nil:
		fmt.Println("no takeover pending")
	case sysproxy.Alive(j.Addr, j.ID):
		fmt.Println("taken over by the engine at", j.Addr)
	default:
		fmt.Println("the engine at", j.Addr, `is gone; run "shunt recover"`)
	}
	return nil
}

func login(args []string) error {
	if len(args) == 1 && args[0] == "install" {
		exe, err := os.Executable()
		if err != nil {
			return err
		}
		return sysproxy.InstallLogin(exe)
	}
	if len(args) == 1 && args[0] == "uninstall" {
		return sysproxy.RemoveLogin()
	}
	return errors.New("use: shunt login install|uninstall")
}

func caCmd(args []string) error {
	dir, err := home.Dir()
	if err != nil {
		return err
	}
	c, err := ca.Load(dir)
	if err != nil {
		return err
	}
	what := "info"
	if len(args) > 0 {
		what = args[0]
	}
	switch what {
	case "info":
		fmt.Printf("certificate  %s\nSHA-256      %s\nexpires      %s\n", c.Path, c.Fingerprint(), c.Cert.NotAfter.Format(time.DateOnly))
		return nil
	case "install":
		return trust(c)
	case "uninstall":
		return untrust(c)
	}
	return errors.New("use: shunt ca info|install|uninstall")
}

func session(args []string) (string, error) {
	if len(args) > 0 {
		return args[0], nil
	}
	dir, err := home.Dir()
	if err != nil {
		return "", err
	}
	return capture.Latest(filepath.Join(dir, "sessions"))
}

func list(args []string) error {
	dir, err := session(args)
	if err != nil {
		return err
	}
	rs, err := capture.Read(dir)
	if err != nil {
		return err
	}
	w := tabwriter.NewWriter(os.Stdout, 0, 4, 2, ' ', 0)
	fmt.Fprintln(w, "ID\tKIND\tSTATUS\tMETHOD\tPROTO\tREQ\tRESP\tTTFB\tTIME\tURL")
	for _, r := range rs {
		fmt.Fprintf(w, "%d\t%s\t%d\t%s\t%s\t%d\t%d\t%.1fms\t%.1fms\t%s\n", r.ID, r.Kind, r.Status, r.Method, r.Proto,
			r.Req.Size, r.Resp.Size, float64(r.FirstByte)/1000, float64(r.Duration)/1000, r.URL)
		if r.Error != "" {
			fmt.Fprintf(w, "\t\t\t\t\t\t\t\t\t  %s\n", r.Error)
		}
	}
	return w.Flush()
}

func show(args []string) error {
	if len(args) == 0 {
		return errors.New("use: shunt show ID [session]")
	}
	id, err := strconv.ParseInt(args[0], 10, 64)
	if err != nil {
		return err
	}
	dir, err := session(args[1:])
	if err != nil {
		return err
	}
	rs, err := capture.Read(dir)
	if err != nil {
		return err
	}
	for _, r := range rs {
		if r.ID != id {
			continue
		}
		fmt.Printf("# %s %s\n\n%s", r.Kind, r.URL, r.ReqHeader)
		if err := r.Req.Copy(dir, os.Stdout); err != nil {
			return err
		}
		fmt.Printf("\n\n%s\n", strings.TrimRight(r.RespHeader, "\r\n"))
		fmt.Printf("\n")
		if err := r.Resp.Copy(dir, os.Stdout); err != nil {
			return err
		}
		if r.RespTrail != "" {
			fmt.Printf("\n# trailers\n%s", r.RespTrail)
		}
		for _, f := range r.Frames {
			fmt.Printf("# frame +%.1fms client=%v op=%d fin=%v len=%d\n", float64(f.At)/1000, f.Client, f.Op, f.Fin, f.Len)
		}
		if t := r.Resp.Truncated; t != "" {
			fmt.Printf("\n# response body cut (%s): kept %d of %d bytes\n", t, r.Resp.Stored, r.Resp.Size)
		}
		return nil
	}
	return fmt.Errorf("no request %d", id)
}
