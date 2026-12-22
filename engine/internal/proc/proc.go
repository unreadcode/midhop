// Package proc finds the local program behind a connection.
package proc

import (
	"path"
	"strings"
)

// App is a program on this machine.
type App struct {
	PID  int
	Name string // what people call it
	Path string // the application bundle, or the executable
}

// pair identifies a connection by the ports at both ends, as seen from the
// program that opened it. Both ends are on this machine.
type pair struct{ local, remote uint16 }

// bundle names the outermost application that holds an executable, so that
// the helper processes of a browser count as the browser.
func bundle(exe string) (name, dir string) {
	if i := strings.Index(exe, ".app/"); i >= 0 {
		dir = exe[:i+len(".app")]
		return strings.TrimSuffix(path.Base(dir), ".app"), dir
	}
	return path.Base(exe), exe
}
