package engine

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/pem"
	"fmt"
	"io"
	"math/big"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"midhop/internal/capture"
	"midhop/internal/rules"
)

// identity writes a certificate and its key to files.
func identity(t *testing.T) (*x509.Certificate, ClientCert) {
	t.Helper()
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	tmpl := &x509.Certificate{SerialNumber: big.NewInt(1), Subject: pkix.Name{CommonName: "ada"},
		NotBefore: time.Now().Add(-time.Hour), NotAfter: time.Now().Add(time.Hour),
		KeyUsage: x509.KeyUsageDigitalSignature, ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageClientAuth}}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, tmpl, key.Public(), key)
	if err != nil {
		t.Fatal(err)
	}
	cert, err := x509.ParseCertificate(der)
	if err != nil {
		t.Fatal(err)
	}
	pk, err := x509.MarshalPKCS8PrivateKey(key)
	if err != nil {
		t.Fatal(err)
	}
	c := ClientCert{Host: "example.com", Cert: filepath.Join(t.TempDir(), "ada.pem"), Key: filepath.Join(t.TempDir(), "ada.key")}
	write(t, c.Cert, pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der}))
	write(t, c.Key, pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: pk}))
	return cert, c
}

func write(t *testing.T, path string, b []byte) {
	t.Helper()
	if err := os.WriteFile(path, b, 0o600); err != nil {
		t.Fatal(err)
	}
}

// asking puts a server that wants a certificate behind example.com.
func asking(t *testing.T, h2 bool, version uint16, auth tls.ClientAuthType, trusted *x509.Certificate) *lab {
	l := newLab(t, http.NotFoundHandler(), h2, true, capture.DefaultLimits)
	pool := x509.NewCertPool()
	pool.AddCert(trusted)
	srv := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		who := "nobody"
		if len(r.TLS.PeerCertificates) > 0 {
			who = r.TLS.PeerCertificates[0].Subject.CommonName
		}
		fmt.Fprint(w, "hello ", who)
	}))
	srv.EnableHTTP2 = h2
	srv.Config.ErrorLog = l.e.Log
	srv.TLS = &tls.Config{ClientAuth: auth, ClientCAs: pool, MaxVersion: version}
	srv.StartTLS()
	t.Cleanup(srv.Close)
	l.clash.hosts.Store("example.com", srv.Listener.Addr().String())
	return l
}

func get(c *http.Client, url string) (int, string, error) {
	resp, err := c.Get(url)
	if err != nil {
		return 0, "", err
	}
	defer resp.Body.Close()
	b, err := io.ReadAll(resp.Body)
	return resp.StatusCode, string(b), err
}

func TestClientCertificate(t *testing.T) {
	cert, files := identity(t)
	for _, h2 := range []bool{false, true} {
		for _, v := range []uint16{tls.VersionTLS12, tls.VersionTLS13} {
			t.Run(fmt.Sprintf("h2=%v %s", h2, tls.VersionName(v)), func(t *testing.T) {
				l := asking(t, h2, v, tls.RequireAndVerifyClientCert, cert)
				if err := l.e.SetClientCerts([]ClientCert{files}); err != nil {
					t.Fatal(err)
				}
				if code, b, err := get(l.client(h2), "https://example.com/"); err != nil || code != 200 || b != "hello ada" {
					t.Fatal(code, b, err)
				}
				rs := l.records(t)
				if k := rs[0].Link.TLS; !k.Asked || k.Sent != "CN=ada" {
					t.Errorf("%+v", k)
				}
			})
		}
	}
}

// Without a certificate the record says what is missing.
func TestClientCertificateIsMissing(t *testing.T) {
	cert, _ := identity(t)
	for _, v := range []uint16{tls.VersionTLS12, tls.VersionTLS13} {
		t.Run(tls.VersionName(v), func(t *testing.T) {
			l := asking(t, false, v, tls.RequireAndVerifyClientCert, cert)
			if code, _, err := get(l.client(false), "https://example.com/"); err == nil && code != 502 {
				t.Errorf("answered %d", code)
			}
			rs := l.records(t)
			if len(rs) != 1 || rs[0].Error == "" || rs[0].Link == nil || !rs[0].Link.TLS.Asked || rs[0].Link.TLS.Sent != "" {
				t.Fatalf("%+v", rs)
			}
			if v == tls.VersionTLS12 && !strings.Contains(rs[0].Error, "asks for a client certificate") {
				t.Error(rs[0].Error)
			}
		})
	}
}

// Identity is shown to the chosen host only, and an optional request for it
// changes nothing.
func TestClientCertificateStaysWithItsHost(t *testing.T) {
	cert, files := identity(t)
	files.Host = "other.test"
	l := asking(t, false, tls.VersionTLS13, tls.VerifyClientCertIfGiven, cert)
	if err := l.e.SetClientCerts([]ClientCert{files}); err != nil {
		t.Fatal(err)
	}
	if code, b, err := get(l.client(false), "https://example.com/"); err != nil || code != 200 || b != "hello nobody" {
		t.Error(code, b, err)
	}
}

// A connection from before the change must not be used after it.
func TestClientCertificateAfterMapRemote(t *testing.T) {
	cert, files := identity(t)
	l := asking(t, true, tls.VersionTLS13, tls.VerifyClientCertIfGiven, cert)
	setRules(t, l, rules.Rule{Kind: rules.MapRemote, URL: "nowhere.test/*", To: "https://example.com"})
	for _, want := range []string{"hello nobody", "hello ada"} {
		if _, b, err := get(l.client(false), "https://nowhere.test/"); err != nil || b != want {
			t.Errorf("%q, want %q, %v", b, want, err)
		}
		if err := l.e.SetClientCerts([]ClientCert{files}); err != nil {
			t.Fatal(err)
		}
	}
}

// A certificate that cannot be read fails where it is needed, with the reason.
func TestUnreadableClientCertificate(t *testing.T) {
	cert, files := identity(t)
	files.Key += ".gone"
	l := asking(t, false, tls.VersionTLS13, tls.RequireAndVerifyClientCert, cert)
	if err := l.e.SetClientCerts([]ClientCert{files}); err == nil {
		t.Error("not reported")
	}
	if code, b, err := get(l.client(false), "https://example.com/"); err != nil || code != 502 || !strings.Contains(b, "ada.key.gone") {
		t.Error(code, b, err)
	}
}

func TestLoadClientCertificate(t *testing.T) {
	_, good := identity(t)
	_, other := identity(t)
	dir := t.TempDir()
	both := filepath.Join(dir, "both.pem")
	a, _ := os.ReadFile(good.Cert)
	b, _ := os.ReadFile(good.Key)
	write(t, both, append(a, b...))
	locked := filepath.Join(dir, "locked.pem")
	write(t, locked, pem.EncodeToMemory(&pem.Block{Type: "ENCRYPTED PRIVATE KEY", Bytes: []byte{1}}))
	p12 := filepath.Join(dir, "ada.p12")
	write(t, p12, []byte{0x30, 0x82, 1, 2})
	for _, c := range []struct{ cert, key, want string }{
		{good.Cert, good.Key, ""},
		{both, "", ""},
		{good.Cert, other.Key, "does not match"},
		{good.Cert, "", "no private key"},
		{good.Cert, locked, "password"},
		{p12, "", "openssl pkcs12"},
		{"ada.pem", good.Key, "full path"},
	} {
		_, err := ClientCert{Host: "a.test", Cert: c.cert, Key: c.key}.load()
		if c.want == "" && err != nil || c.want != "" && (err == nil || !strings.Contains(err.Error(), c.want)) {
			t.Errorf("%s, %s: %v, want %q", c.cert, c.key, err, c.want)
		}
	}
}
