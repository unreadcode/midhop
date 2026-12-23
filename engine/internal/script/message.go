package script

import (
	"strings"
	"unicode/utf8"

	"github.com/dop251/goja"
)

type field struct{ name, line string }

// message is what a script sees of a Message.
type message struct {
	vm     *goja.Runtime
	js     *goja.Object
	m      Message
	fields []field
	fixed  bool // it can only be read
}

func newMessage(vm *goja.Runtime, m Message, fixed, response bool, limit int) *message {
	it := &message{vm: vm, js: vm.NewObject(), m: m, fixed: fixed}
	for line := range strings.Lines(m.Header) {
		if n := len(it.fields); n > 0 && (line[0] == ' ' || line[0] == '\t') {
			it.fields[n-1].line += line
			continue
		}
		name, _, _ := strings.Cut(line, ":")
		it.fields = append(it.fields, field{strings.TrimSpace(name), line})
	}
	prop := func(name string, get func() goja.Value, set func(goja.Value)) {
		_ = it.js.DefineAccessorProperty(name,
			vm.ToValue(func(goja.FunctionCall) goja.Value { return get() }),
			vm.ToValue(func(call goja.FunctionCall) goja.Value {
				it.mayChange()
				if set == nil {
					panic(vm.NewTypeError("%s cannot be changed", name))
				}
				set(call.Argument(0))
				return goja.Undefined()
			}), goja.FLAG_FALSE, goja.FLAG_TRUE)
	}
	if response {
		prop("status", func() goja.Value { return vm.ToValue(it.m.Status) }, func(v goja.Value) { it.m.Status = int(v.ToInteger()) })
	} else {
		prop("method", func() goja.Value { return vm.ToValue(it.m.Method) }, func(v goja.Value) { it.m.Method = v.String() })
		prop("url", func() goja.Value { return vm.ToValue(it.m.URL) }, func(v goja.Value) { it.m.URL = v.String() })
	}
	headers := it.headers()
	prop("headers", func() goja.Value { return headers }, nil)
	prop("body", func() goja.Value {
		if !utf8.Valid(it.m.Body) {
			panic(vm.NewTypeError("the content is not UTF-8 text"))
		}
		return vm.ToValue(string(it.m.Body))
	}, func(v goja.Value) {
		var body []byte
		switch x := v.Export().(type) {
		case nil:
		case string:
			body = []byte(x)
		case []byte: // Uint8Array
			body = append(body, x...)
		case goja.ArrayBuffer:
			body = append(body, x.Bytes()...)
		default:
			panic(vm.NewTypeError("the content must be text, use JSON.stringify for objects"))
		}
		if len(body) > limit {
			panic(vm.NewTypeError("the new content is too large"))
		}
		it.m.Body = body
	})
	return it
}

func (it *message) mayChange() {
	if it.fixed {
		panic(it.vm.NewTypeError("the request has already been sent"))
	}
}

func (it *message) header() string {
	var b strings.Builder
	for _, f := range it.fields {
		b.WriteString(f.line)
	}
	return b.String()
}

// headers works like Headers in a browser.
func (it *message) headers() *goja.Object {
	vm, o := it.vm, it.vm.NewObject()
	value := func(f field) string {
		_, v, _ := strings.Cut(f.line, ":")
		return strings.TrimSpace(strings.NewReplacer("\r", "", "\n", "").Replace(v))
	}
	all := func(name string) (out []string) {
		for _, f := range it.fields {
			if strings.EqualFold(f.name, name) {
				out = append(out, value(f))
			}
		}
		return out
	}
	line := func(call goja.FunctionCall) field {
		it.mayChange()
		name, v := strings.TrimSpace(call.Argument(0).String()), call.Argument(1).String()
		if name == "" || strings.ContainsAny(name, ":\r\n") || strings.ContainsAny(v, "\r\n") {
			panic(vm.NewTypeError("%q is not a header", name+": "+v))
		}
		return field{name, name + ": " + v + "\r\n"}
	}
	remove := func(name string) (at int) {
		at = -1
		kept := it.fields[:0:0]
		for _, f := range it.fields {
			if !strings.EqualFold(f.name, name) {
				kept = append(kept, f)
			} else if at < 0 {
				at = len(kept)
			}
		}
		it.fields = kept
		return at
	}
	method := func(name string, f func(goja.FunctionCall) goja.Value) { _ = o.Set(name, f) }
	method("get", func(call goja.FunctionCall) goja.Value {
		if v := all(call.Argument(0).String()); v != nil {
			return vm.ToValue(strings.Join(v, ", "))
		}
		return goja.Null()
	})
	method("getAll", func(call goja.FunctionCall) goja.Value {
		list := []any{}
		for _, v := range all(call.Argument(0).String()) {
			list = append(list, v)
		}
		return vm.NewArray(list...)
	})
	method("has", func(call goja.FunctionCall) goja.Value { return vm.ToValue(all(call.Argument(0).String()) != nil) })
	method("set", func(call goja.FunctionCall) goja.Value {
		f := line(call)
		if at := remove(f.name); at >= 0 { // it stays in its place
			it.fields = append(it.fields[:at:at], append([]field{f}, it.fields[at:]...)...)
		} else {
			it.fields = append(it.fields, f)
		}
		return goja.Undefined()
	})
	method("append", func(call goja.FunctionCall) goja.Value {
		it.fields = append(it.fields, line(call))
		return goja.Undefined()
	})
	method("delete", func(call goja.FunctionCall) goja.Value {
		it.mayChange()
		remove(call.Argument(0).String())
		return goja.Undefined()
	})
	method("entries", func(goja.FunctionCall) goja.Value {
		var list []any
		for _, f := range it.fields {
			list = append(list, vm.NewArray(f.name, value(f)))
		}
		return vm.NewArray(list...)
	})
	return o
}
