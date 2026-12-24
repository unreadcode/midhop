// Command tapira is the headless capture engine (Sprint 0).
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
	"net"
	"net/http"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"runtime"
	"slices"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"text/tabwriter"
	"time"

	"tapira/internal/ca"
	"tapira/internal/capture"
	"tapira/internal/control"
	"tapira/internal/dial"
	"tapira/internal/engine"
	"tapira/internal/home"
	"tapira/internal/rules"
	"tapira/internal/runenv"
	"tapira/internal/sysproxy"
)

const usage = `Usage:
  tapira run [flags] -- command [args]   capture one program, system settings untouched
  tapira serve [flags]                   run the proxy; --system-proxy takes over the system proxy
  tapira ls [session]                    list captured requests of the latest session
  tapira show ID [session]               print one captured request
  tapira ca info|install|uninstall       manage the local root certificate
  tapira status                          show the system proxy and any pending takeover
  tapira recover                         give back the system proxy after a crash
  tapira login install|uninstall         run "recover" at every login
  tapira version                         print the version

Run "tapira serve -h" for flags.
`

// version is set by the release build.
var version = "dev"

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
	case "version":
		fmt.Println("tapira", version)
	default:
		fmt.Fprint(os.Stderr, usage)
		code = 2
	}
	if err != nil {
		if errors.Is(err, flag.ErrHelp) {
			os.Exit(0)
		}
		fmt.Fprintln(os.Stderr, "tapira:", err)
		if code == 0 {
			code = 1
		}
	}
	os.Exit(code)
}

type options struct {
	listen, upstream, upstreamCA, passthrough string
	lan, system, managed                      bool
	clientCerts                               []engine.ClientCert
	reverse                                   []engine.Reverse
}

func parse(name string, args []string, defaults control.Settings) (options, []string, error) {
	var o options
	fs := flag.NewFlagSet(name, flag.ContinueOnError)
	def := "127.0.0.1:9080"
	if name == "run" {
		def = "127.0.0.1:0"
	}
	fs.StringVar(&o.listen, "listen", def, "address to listen on")
	fs.StringVar(&o.upstream, "upstream", defaults.Upstream, "auto, direct, http://host:port or socks5://host:port")
	fs.StringVar(&o.upstreamCA, "upstream-ca", "", "PEM file with extra roots for servers")
	fs.StringVar(&o.passthrough, "passthrough", strings.Join(defaults.Passthrough, ","), "comma-separated hosts to tunnel without decrypting")
	fs.Func("client-cert", "host=cert.pem[,key.pem] to show when that server asks for a client certificate; may be repeated", func(v string) error {
		c, err := parseClientCert(v)
		o.clientCerts = append(o.clientCerts, c)
		return err
	})
	fs.Func("reverse", "port=https://api.example.com, a port of this machine that stands for that server; may be repeated", func(v string) error {
		r, err := parseReverse(v)
		o.reverse = append(o.reverse, r)
		return err
	})
	fs.BoolVar(&o.lan, "lan", false, "allow listening on a non-loopback address")
	if name == "serve" {
		fs.BoolVar(&o.system, "system-proxy", false, "take over the system proxy while running")
		fs.BoolVar(&o.managed, "managed", false, "started by the UI: log to engine.log in the data directory")
	}
	if err := fs.Parse(args); err != nil {
		return o, nil, err
	}
	if o.clientCerts == nil {
		o.clientCerts = defaults.ClientCerts
	}
	if o.reverse == nil {
		o.reverse = defaults.Reverse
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
			if !o.managed {
				return nil, err
			}
			// The app must start, or its settings could not be reached.
			// Taking over the system proxy fails with the same reason.
			fmt.Fprintln(os.Stderr, "tapira:", err)
			up = "direct"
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
	list, err := rules.Load(dir)
	if err != nil {
		return nil, err
	}
	for _, c := range o.clientCerts {
		if err := c.Check(); err != nil && !o.managed {
			return nil, err
		} else if err != nil {
			fmt.Fprintln(os.Stderr, "tapira:", err)
		}
	}
	store, err := openStore(filepath.Join(dir, "sessions"), o.managed)
	if err != nil {
		return nil, err
	}
	e := &engine.Engine{
		CA: root, Dialer: &dial.Dialer{Upstream: u, Bypass: bypass}, Store: store, Roots: pool, Rules: list,
		Passthrough: strings.FieldsFunc(o.passthrough, func(r rune) bool { return r == ',' }),
		Log:         log.New(os.Stderr, "tapira: ", log.Ltime),
	}
	_ = e.SetClientCerts(o.clientCerts) // reported above
	if err := listen(e, o); err != nil {
		store.Close()
		return nil, err
	}
	for r, err := range e.SetReverse(o.reverse) {
		if !o.managed {
			e.Close()
			store.Close()
			return nil, err
		}
		fmt.Fprintf(os.Stderr, "tapira: %d to %s: %v\n", r.Port, r.To, err) // the settings show it
	}
	if err := store.Mark(e.ClientAddr(), e.ID, o.managed); err != nil {
		e.Close()
		store.Close()
		return nil, err
	}
	desc := "direct"
	if u != nil {
		desc = u.Redacted()
	}
	fmt.Fprintf(os.Stderr, "tapira: listening on %s, upstream %s\n", e.Addr(), desc)
	if err := e.CheckLoop(context.Background()); err != nil && o.managed && !errors.Is(err, engine.ErrUpstreamLoop) {
		fmt.Fprintln(os.Stderr, "tapira:", err) // the app offers to go on without it
	} else if err != nil {
		e.Close()
		store.Close()
		return nil, err
	}
	return e, nil
}

// listen opens the proxy port. The app must work without a word from the user
// even if another program has the port, so its engine moves on to another one.
func listen(e *engine.Engine, o options) error {
	err := e.Listen(o.listen)
	if !o.managed {
		return err
	}
	for range 10 { // an engine from before the lock may be about to end
		if !portInUse(err) {
			return err
		}
		time.Sleep(100 * time.Millisecond)
		err = e.Listen(o.listen)
	}
	host, port, serr := net.SplitHostPort(o.listen)
	first, nerr := strconv.Atoi(port)
	if serr != nil || nerr != nil {
		return err
	}
	for i := 1; i < 10 && portInUse(err) && first+i < 1<<16; i++ {
		err = e.Listen(net.JoinHostPort(host, strconv.Itoa(first+i)))
	}
	if portInUse(err) {
		err = e.Listen(net.JoinHostPort(host, "0"))
	}
	if err == nil {
		fmt.Fprintf(os.Stderr, "tapira: %s is used by another program\n", o.listen)
	}
	return err
}

func portInUse(err error) bool {
	const windows = syscall.Errno(10048) // WSAEADDRINUSE
	return errors.Is(err, syscall.EADDRINUSE) || runtime.GOOS == "windows" && errors.Is(err, windows)
}

// maxKept is how many requests stay when the user quits, if they are to stay.
// Marked ones come on top.
const maxKept = 50_000

// openStore starts a session. The app continues the one it lost in a crash, or
// was told to keep.
func openStore(root string, managed bool) (*capture.Store, error) {
	lim := capture.DefaultLimits
	if managed {
		if dir := capture.Crashed(root, sysproxy.Alive); dir != "" {
			s, err := capture.Reopen(dir, lim)
			if err == nil {
				return s, nil
			}
			fmt.Fprintln(os.Stderr, "tapira: the previous session cannot be continued:", err)
		}
	}
	if err := capture.Prune(root, lim.Total, sysproxy.Alive); err != nil {
		fmt.Fprintln(os.Stderr, "tapira: old sessions:", err)
	}
	return capture.Open(root, lim)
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
	o, rest, err := parse("run", args, control.Settings{Upstream: "auto"})
	if err != nil {
		return 2, err
	}
	if len(rest) == 0 {
		return 2, errors.New("nothing to run; use: tapira run -- command")
	}
	dir, err := home.Dir()
	if err != nil {
		return 1, err
	}
	e, err := start(o, dir, systemState())
	if err != nil {
		return 1, err
	}
	defer func() { e.Close(); e.Store.Close(); _ = e.Store.Unmark() }()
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
	settled(e.Store)
	if h := hint(e.Store); h != "" {
		fmt.Fprintln(os.Stderr, "tapira:", h)
	}
	var ee *exec.ExitError
	if err != nil && !errors.As(err, &ee) {
		return 1, err
	}
	return exitCode(c.ProcessState), nil
}

func serve(args []string) error {
	dir, err := home.Dir()
	if err != nil {
		return err
	}
	unlock, err := control.Lock(dir, 30*time.Second)
	if err != nil {
		return err
	}
	defer unlock()
	if slices.Contains(args, "--managed") {
		// From here on, so that the previous engine can still write its log.
		f, err := os.OpenFile(filepath.Join(dir, "engine.log"), os.O_CREATE|os.O_TRUNC|os.O_WRONLY, 0o600)
		if err != nil {
			return err
		}
		os.Stderr = f // the UI does not keep a pipe open, so it may come and go
	}
	kept, err := loadSettings(dir)
	if err != nil {
		return err
	}
	o, _, err := parse("serve", args, kept.Get())
	if err != nil {
		return err
	}
	ctl, err := control.Listen(dir)
	if err != nil && !errors.Is(err, errors.ErrUnsupported) {
		return err
	}
	if ctl != nil {
		defer ctl.Close()
	}
	// Without a backend the engine still works, only not system-wide.
	backend, berr := sysproxy.New()
	if berr != nil && o.system {
		return berr
	}
	var cur sysproxy.State
	if berr == nil {
		stale, err := recoverStale(backend, dir)
		if err != nil {
			return err
		}
		if cur, err = sysproxy.Active(backend, stale); err != nil && o.system {
			return err
		}
	}
	e, err := start(o, dir, cur)
	if err != nil {
		return err
	}
	restored := 0
	if e.Store.Count() > 0 && !e.Store.Kept() {
		_, restored = e.Store.List(capture.Filter{}, 0, 0)
	}
	quit := false // the user ended the app, as opposed to a logout or a crash
	var cleared int64
	defer func() {
		e.Close()
		e.Store.Close()
		switch {
		case !o.managed:
			_ = e.Store.Unmark()
		case quit && kept.Get().KeepSession:
			if err := e.Store.Keep(cleared, maxKept); err != nil {
				fmt.Fprintln(os.Stderr, "tapira: keep the session:", err)
			}
		case quit:
			if err := e.Store.Remove(); err != nil {
				fmt.Fprintln(os.Stderr, "tapira: clear the session:", err)
			}
		}
	}()

	sig := make(chan os.Signal, 4)
	signal.Notify(sig, stopSignals...)
	t := &takeover{backend: backend, dir: dir, e: e, auto: o.upstream == "auto", guardian: startGuardian}
	defer func() {
		if err := t.Set(false); err != nil {
			fmt.Fprintln(os.Stderr, "tapira: rollback failed, the guardian will retry:", err)
		}
	}()
	if o.system {
		if err := t.Set(true); err != nil {
			return err
		}
	}

	stop, once := make(chan struct{}), sync.Once{}
	if ctl != nil {
		api := &control.Engine{
			Store: e.Store, SetSystemProxy: t.Set, Shutdown: func(keep bool, after int64) {
				once.Do(func() { quit, cleared = !keep, after; close(stop) })
			},
			Trusted: e.CA.Trusted, Trust: func() error { return trust(e.CA) },
			Share: e.Share, Devices: e.Devices, Rules: e.Rules, Replay: e.Replay, Sockets: e, Holds: e,
			Settings: func() control.Settings {
				s := kept.Get()
				e.Explain(s.Reverse)
				return s
			},
			SetSettings: func(s control.Settings) error { return kept.Set(s, t, e) },
			Direct:      func() { e.Dialer.Use(nil) },
			Certificate: func() control.Certificate {
				return control.Certificate{Path: e.CA.Path, Fingerprint: e.CA.Fingerprint(), Expires: e.CA.Cert.NotAfter, Trusted: e.CA.Trusted()}
			},
			Untrust: func() error {
				if t.State() == "on" {
					return errors.New("stop capturing all apps first")
				}
				return untrust(e.CA)
			},
			Status: func() control.Status {
				up := "direct"
				if u := e.Dialer.Current(); u != nil {
					up = u.Redacted()
				}
				return control.Status{ID: e.ID, Managed: o.managed, Addr: e.ClientAddr(), Shared: e.Shared(), Upstream: up, Down: e.Dialer.Down(), SystemProxy: t.State(), Restored: restored}
			},
		}
		srv := &http.Server{Handler: api.Handler(), ReadHeaderTimeout: 10 * time.Second}
		defer srv.Close()
		go func() { _ = srv.Serve(ctl) }()
	}
	select {
	case <-sig:
	case <-stop:
	}
	return nil
}

func printNotes(notes []string) {
	for _, n := range notes {
		fmt.Fprintln(os.Stderr, "tapira: system proxy:", n)
	}
}

// guard is the process that rolls back if this one dies.
type guard struct {
	gone <-chan struct{} // closed when it exits
	stop func()          // ends it and waits
}

func startGuardian(dir, id string) (*guard, error) {
	exe, err := os.Executable()
	if err != nil {
		return nil, err
	}
	return startGuardianBeside(exe, dir, id)
}

func startGuardianBeside(exe, dir, id string) (*guard, error) {
	// The app has this program under a second name, so that a list of processes
	// tells the two apart. Without it, or if it does not work, this one does.
	named := filepath.Join(filepath.Dir(exe), "tapira-guardian"+filepath.Ext(exe))
	if _, err := os.Stat(named); err == nil {
		if g, err := startGuardianAt(named, dir, id); err == nil {
			return g, nil
		}
	}
	return startGuardianAt(exe, dir, id)
}

func startGuardianAt(exe, dir, id string) (*guard, error) {
	c := exec.Command(exe, "guardian", id)
	c.Env = append(os.Environ(), "TAPIRA_HOME="+dir)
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
		_ = c.Process.Kill()
		_ = c.Wait()
		return nil, fmt.Errorf("guardian did not report ready: %w", err)
	}
	gone := make(chan struct{})
	go func() { _ = c.Wait(); in.Close(); close(gone) }()
	return &guard{gone: gone, stop: func() {
		in.Close()
		select {
		case <-gone:
		case <-time.After(5 * time.Second):
			_ = c.Process.Kill()
			<-gone
		}
	}}, nil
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
		fmt.Println("the engine at", j.Addr, `is gone; run "tapira recover"`)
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
	return errors.New("use: tapira login install|uninstall")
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
	return errors.New("use: tapira ca info|install|uninstall")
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
			r.Req.Size, r.Resp.Size, float64(r.FirstByte)/1000, float64(r.Duration)/1000, strings.TrimSpace(r.URL+"  "+r.Op))
		if r.Error != "" {
			fmt.Fprintf(w, "\t\t\t\t\t\t\t\t\t  %s\n", r.Error)
		}
		if r.Fault != nil {
			for _, e := range r.Fault.Errors {
				fmt.Fprintf(w, "\t\t\t\t\t\t\t\t\t  %s: %q\n", r.Fault.Kind, e.Message) // the server chose it
			}
		}
	}
	return w.Flush()
}

func show(args []string) error {
	if len(args) == 0 {
		return errors.New("use: tapira show ID [session]")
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
