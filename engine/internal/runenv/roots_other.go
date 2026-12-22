//go:build !darwin && !windows

package runenv

import (
	"errors"
	"os"
)

func systemRoots() ([]byte, error) {
	for _, p := range []string{"/etc/ssl/certs/ca-certificates.crt", "/etc/pki/tls/certs/ca-bundle.crt", "/etc/ssl/cert.pem"} {
		if b, err := os.ReadFile(p); err == nil {
			return b, nil
		}
	}
	return nil, errors.New("no certificate bundle found")
}
