package engine

import (
	"crypto/tls"
	"encoding/pem"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"

	"tapira/internal/dial"
)

// ClientCert is what the engine shows to a server that asks who the client
// is. The client's own certificate cannot be passed on: its key never leaves
// the client.
type ClientCert struct {
	Host string `json:"host"`          // covers subdomains, too
	Cert string `json:"cert"`          // PEM file with the certificate and any intermediate ones
	Key  string `json:"key,omitempty"` // PEM file with the key, or empty if Cert holds it
}

// loadedCert is read once, so that no connection waits for the disk.
type loadedCert struct {
	host string
	cert tls.Certificate
	err  error
}

// Check reports why a certificate could not be used.
func (c ClientCert) Check() error {
	_, err := c.load()
	return err
}

func (c ClientCert) load() (tls.Certificate, error) {
	var none tls.Certificate
	keyPath := c.Key
	if keyPath == "" {
		keyPath = c.Cert
	}
	for _, p := range []string{c.Cert, keyPath} {
		if !filepath.IsAbs(p) {
			return none, fmt.Errorf("client certificate for %s: %q is not a full path", c.Host, p)
		}
	}
	cert, err := os.ReadFile(c.Cert)
	if err != nil {
		return none, fmt.Errorf("client certificate for %s: %w", c.Host, err)
	}
	key, err := os.ReadFile(keyPath)
	if err != nil {
		return none, fmt.Errorf("client certificate for %s: %w", c.Host, err)
	}
	if err := usable(c.Cert, cert, keyPath, key); err != nil {
		return none, fmt.Errorf("client certificate for %s: %w", c.Host, err)
	}
	out, err := tls.X509KeyPair(cert, key)
	if err != nil {
		return none, fmt.Errorf("client certificate for %s: %w", c.Host, err)
	}
	return out, nil
}

// usable explains the usual mistakes better than crypto/tls does.
func usable(certPath string, cert []byte, keyPath string, key []byte) error {
	if b, _ := pem.Decode(cert); b == nil {
		return fmt.Errorf("%s is not a PEM file; convert a .p12 or .pfx file with: openssl pkcs12 -in FILE -out client.pem -nodes", certPath)
	}
	for rest := key; ; {
		var b *pem.Block
		if b, rest = pem.Decode(rest); b == nil {
			return fmt.Errorf("%s holds no private key", keyPath)
		}
		if !strings.HasSuffix(b.Type, "PRIVATE KEY") {
			continue
		}
		if strings.HasPrefix(b.Type, "ENCRYPTED") || strings.Contains(b.Headers["Proc-Type"], "ENCRYPTED") {
			return fmt.Errorf("%s is protected by a password; remove it with: openssl pkey -in FILE -out client.key", keyPath)
		}
		return nil
	}
}

// SetClientCerts applies to new connections. A certificate that cannot be
// read is reported, and again where a server asks for it.
func (e *Engine) SetClientCerts(list []ClientCert) error {
	var errs []error
	loaded := make([]loadedCert, 0, len(list))
	for _, c := range list {
		cert, err := c.load()
		loaded = append(loaded, loadedCert{c.Host, cert, err})
		errs = append(errs, err)
	}
	e.certs.Store(&loaded)
	if e.remote != nil {
		e.remote.CloseIdleConnections() // these were opened with the old ones
	}
	return errors.Join(errs...)
}

// identify answers a server that asks for a certificate, and notes that on
// the connection.
func (e *Engine) identify(c *helloConn, name string) (*tls.Certificate, error) {
	c.asked = true
	if p := e.certs.Load(); p != nil {
		for i := range *p {
			l := &(*p)[i]
			if !dial.Match([]string{l.host}, name) {
				continue
			}
			if l.err != nil {
				return nil, l.err
			}
			c.sent = l.cert.Leaf.Subject.String()
			return &l.cert, nil
		}
	}
	return &tls.Certificate{}, nil // sends none
}

// identified tells whether the server at the other end of t asked for a
// certificate, and which one it got.
func identified(t *tls.Conn) (asked bool, sent string) {
	if c, ok := t.NetConn().(*helloConn); ok {
		return c.asked, c.sent
	}
	return false, ""
}
