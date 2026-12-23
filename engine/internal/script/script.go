// Package script runs the user's JavaScript on a request or a response. A
// script sees one message and nothing else: no files, no network, no timers,
// and nothing that an earlier run left behind.
package script

import (
	"errors"
	"fmt"
	"runtime/metrics"
	"strings"
	"sync/atomic"
	"time"

	"github.com/dop251/goja"
	"github.com/dop251/goja/parser"
)

// Limits. Variables only for the tests.
var (
	maxTime = 3 * time.Second
	maxHeap = uint64(512 << 20) // how much the whole heap may grow meanwhile
)

const (
	maxCalls = 2000 // the depth of the call stack
	maxLog   = 2000 // bytes of what console.log keeps
)

// slots limits how many scripts run at the same time. One that cannot be
// stopped, such as a regular expression that takes forever, keeps its slot, so
// that only a few of them can take processor time.
var (
	slots = make(chan struct{}, 8)
	stuck atomic.Int32
)

var (
	errSlow = errors.New("the script took too long")
	errBusy = errors.New("too many scripts are still running")
	errHeap = errors.New("the script used too much memory")
)

// Script is a program that has been checked. It can run many times at once.
type Script struct {
	prog *goja.Program
	// Whether it wants to see requests and responses.
	OnRequest, OnResponse bool
}

// Message is what a script can read and change.
type Message struct {
	Method string // of the request, also for a response
	URL    string
	Status int    // of a response
	Header string // one field per line
	Body   []byte
}

// Compile checks a program and finds out what it is for.
func Compile(src string) (*Script, error) {
	// A source map would be read from a file that the script names.
	ast, err := parser.ParseFile(nil, "", src, 0, parser.WithDisableSourceMaps)
	if err != nil {
		var list parser.ErrorList
		if errors.As(err, &list) && len(list) > 0 {
			return nil, fmt.Errorf("line %d: %s", list[0].File.Position(list[0].Offset).Line, list[0].Message)
		}
		return nil, err
	}
	prog, err := goja.CompileAST(ast, false)
	if err != nil {
		return nil, plain(err)
	}
	s, err := guard(func(vm *goja.Runtime) (*Script, error) {
		s := &Script{prog: prog}
		if err := s.load(vm, new(strings.Builder)); err != nil {
			return nil, err
		}
		_, s.OnRequest = goja.AssertFunction(vm.Get("onRequest"))
		_, s.OnResponse = goja.AssertFunction(vm.Get("onResponse"))
		return s, nil
	})
	if err != nil {
		return nil, err
	}
	if !s.OnRequest && !s.OnResponse {
		return nil, errors.New("the script has neither a function onRequest nor onResponse")
	}
	return s, nil
}

// Run calls onRequest, or onResponse if there is a response. It returns the
// message as the script left it, with a body of at most limit bytes, and what
// the script logged. Whether the message is valid is left to the caller.
func (s *Script) Run(request Message, response *Message, limit int) (Message, string, error) {
	type result struct {
		m   Message
		log string
	}
	// A script that is given up may still be running, so it shares nothing
	// that changes.
	r, err := guard(func(vm *goja.Runtime) (r result, err error) {
		var log strings.Builder
		defer func() { r.log = log.String() }()
		if err := s.load(vm, &log); err != nil {
			return r, err
		}
		it, name := newMessage(vm, request, response != nil, false, limit), "onRequest"
		args := []goja.Value{it.js}
		if response != nil {
			it, name = newMessage(vm, *response, false, true, limit), "onResponse"
			args = []goja.Value{it.js, args[0]}
		}
		f, ok := goja.AssertFunction(vm.Get(name))
		if !ok {
			return r, fmt.Errorf("%s is not a function", name)
		}
		v, err := f(goja.Undefined(), args...)
		if err != nil {
			return r, err
		}
		if p, ok := v.Export().(*goja.Promise); ok && p.State() != goja.PromiseStateFulfilled {
			if p.State() == goja.PromiseStateRejected {
				return r, fmt.Errorf("%v", p.Result())
			}
			return r, fmt.Errorf("%s waits for something that will not come", name)
		}
		r.m = it.m
		r.m.Header = it.header()
		return r, nil
	})
	return r.m, r.log, err
}

// load runs the program itself, which defines the functions.
func (s *Script) load(vm *goja.Runtime, log *strings.Builder) error {
	print := func(call goja.FunctionCall) goja.Value {
		var line []string
		for _, a := range call.Arguments {
			text := a.String()
			if o, ok := a.(*goja.Object); ok && o.ClassName() != "Error" {
				if b, err := o.MarshalJSON(); err == nil {
					text = string(b)
				}
			}
			line = append(line, text)
		}
		if room := maxLog - log.Len(); room > 0 {
			text := strings.Join(line, " ") + "\n"
			if len(text) > room {
				text = strings.ToValidUTF8(text[:room], "") + "…\n"
			}
			log.WriteString(text)
		}
		return goja.Undefined()
	}
	console := vm.NewObject()
	for _, name := range []string{"log", "info", "warn", "error", "debug"} {
		_ = console.Set(name, print)
	}
	_ = vm.Set("console", console)
	_, err := vm.RunProgram(s.prog)
	return err
}

// guard runs f with a new runtime, and gives it up when it takes too long.
func guard[T any](f func(*goja.Runtime) (T, error)) (T, error) {
	var none T
	if int(stuck.Load()) == cap(slots) {
		return none, errBusy
	}
	late := time.NewTimer(maxTime)
	defer late.Stop()
	select {
	case slots <- struct{}{}:
	case <-late.C:
		return none, errBusy
	}
	type result struct {
		v   T
		err error
	}
	vm := goja.New()
	vm.SetMaxCallStackSize(maxCalls)
	done := make(chan result, 1)
	ended := make(chan struct{})
	go func() {
		defer close(ended)
		defer func() { <-slots }()
		var r result
		defer func() {
			if p := recover(); p != nil {
				r = result{err: fmt.Errorf("the script failed: %v", p)}
			}
			done <- r
		}()
		r.v, r.err = f(vm)
	}()

	before := heap()
	watch := time.NewTicker(20 * time.Millisecond)
	defer watch.Stop()
	for {
		var why error
		select {
		case r := <-done:
			return r.v, plain(r.err)
		case <-late.C:
			why = errSlow
		case <-watch.C:
			if now := heap(); now > before && now-before > maxHeap {
				why = errHeap
			}
		}
		if why == nil {
			continue
		}
		vm.Interrupt(why)
		select {
		case <-ended:
		case <-time.After(100 * time.Millisecond):
			stuck.Add(1)
			go func() {
				<-ended
				stuck.Add(-1)
			}()
		}
		return none, why
	}
}

func heap() uint64 {
	s := []metrics.Sample{{Name: "/memory/classes/heap/objects:bytes"}}
	metrics.Read(s)
	return s[0].Value.Uint64()
}

// plain says what went wrong and in which line, without the call stack.
func plain(err error) error {
	var e *goja.Exception
	if !errors.As(err, &e) {
		return err
	}
	text := "the script failed"
	if v := e.Value(); v != nil {
		text = v.String()
	}
	for _, f := range e.Stack() {
		if line := f.Position().Line; line > 0 {
			return fmt.Errorf("line %d: %s", line, text)
		}
	}
	return errors.New(text)
}
