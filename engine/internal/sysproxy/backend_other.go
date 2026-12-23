//go:build !darwin && !windows

package sysproxy

import (
	"encoding/json"
	"errors"
	"os"

	"tapira/internal/home"
)

// fileBackend stands in for the system settings in tests. Desktop Linux is
// not supported yet.
type fileBackend string

// New returns the test backend named by TAPIRA_FAKE_SYSPROXY.
func New() (Backend, error) {
	if p := os.Getenv("TAPIRA_FAKE_SYSPROXY"); p != "" {
		return fileBackend(p), nil
	}
	return nil, errors.New("the system proxy is only supported on macOS and Windows so far")
}

func (f fileBackend) Get() (State, error) {
	b, err := os.ReadFile(string(f))
	if err != nil {
		return nil, err
	}
	s := State{}
	return s, json.Unmarshal(b, &s)
}

func (f fileBackend) Set(s State) error {
	cur, err := f.Get()
	if err != nil {
		return err
	}
	for k, e := range s {
		cur[k] = e
	}
	b, err := json.MarshalIndent(cur, "", "  ")
	if err != nil {
		return err
	}
	return home.WriteAtomic(string(f), b)
}

func InstallLogin(string) error { return nil }
func RemoveLogin() error        { return nil }
