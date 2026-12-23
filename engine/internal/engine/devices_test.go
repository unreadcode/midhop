package engine

import (
	"bytes"
	"crypto/tls"
	"crypto/x509"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"
	"time"

	"tapira/internal/ca"
	"tapira/internal/capture"
	"tapira/internal/dial"
)

func TestDevice(t *testing.T) {
	ip := ownIP(t)
	web := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { _, _ = io.WriteString(w, "secret") }))
	defer web.Close()
	root, err := ca.Load(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	store, err := capture.Open(t.TempDir(), capture.Limits{})
	if err != nil {
		t.Fatal(err)
	}
	defer store.Close()
	servers := x509.NewCertPool()
	servers.AddCert(web.Certificate())
	e := &Engine{CA: root, Dialer: &dial.Dialer{}, Store: store, Roots: servers}
	if err := e.Listen("127.0.0.1:0"); err != nil {
		t.Fatal(err)
	}
	defer e.Close()
	if err := e.Share(ip); err != nil {
		t.Fatal(err)
	}
	client := func(proxy string, trusted *x509.CertPool) *http.Client {
		tr := &http.Transport{DisableKeepAlives: true, TLSClientConfig: &tls.Config{RootCAs: trusted}}
		if proxy != "" {
			tr.Proxy = http.ProxyURL(&url.URL{Scheme: "http", Host: proxy})
		}
		return &http.Client{Transport: tr, Timeout: 10 * time.Second}
	}
	get := func(c *http.Client, url, agent, lang string) (int, string, string) {
		t.Helper()
		req, _ := http.NewRequest("GET", url, nil)
		req.Header.Set("User-Agent", agent)
		req.Header.Set("Accept-Language", lang)
		r, err := c.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		defer r.Body.Close()
		b, _ := io.ReadAll(r.Body)
		return r.StatusCode, r.Header.Get("Content-Type"), string(b)
	}
	const iPhone = "Mozilla/5.0 (iPhone; CPU iPhone OS 19_0 like Mac OS X)"

	// Programs and websites on this computer get nothing.
	if code, _, _ := get(client("", nil), "http://"+e.Addr()+"/", iPhone, ""); code != 400 || len(e.Devices()) != 0 {
		t.Fatalf("loopback: %d, %v", code, e.Devices())
	}
	direct, page := client("", nil), "http://"+e.Shared()
	code, kind, body := get(direct, page+"/", iPhone, "zh-CN,zh;q=0.9")
	if code != 200 || !strings.HasPrefix(kind, "text/html") || !strings.Contains(body, "证书信任设置") ||
		!strings.Contains(body, "<dd>"+ip+"</dd>") || strings.Contains(body, "Android") {
		t.Errorf("page: %d %s\n%s", code, kind, body)
	}
	if d := e.Devices(); len(d) != 1 || !d[0].Page || d[0].Cert || d[0].Proxied || d[0].Name != "iPhone" || d[0].IP != ip {
		t.Errorf("after the page: %+v", d)
	}
	if _, _, body = get(direct, page+"/", "Android 15", "zh-TW"); !strings.Contains(body, "仍要安裝") || strings.Contains(body, "Safari") {
		t.Errorf("Android:\n%s", body)
	}
	if _, _, body = get(direct, page+"/", "curl", "fr"); !strings.Contains(body, "Install anyway") || !strings.Contains(body, "Safari") {
		t.Errorf("others:\n%s", body)
	}
	if code, _, _ = get(direct, page+"/ca.key", iPhone, ""); code != 400 {
		t.Errorf("something else: %d", code)
	}

	// Once the device uses the proxy, it asks for the page through it.
	through := client(e.Shared(), nil)
	code, kind, body = get(through, page+CertPath, iPhone, "")
	if code != 200 || kind != "application/x-x509-ca-cert" || !bytes.Equal([]byte(body), root.Cert.Raw) {
		t.Errorf("certificate: %d %s, %d bytes", code, kind, len(body))
	}
	if d := e.Devices()[0]; !d.Cert || !d.Proxied || d.HTTPS || d.Refused != "" {
		t.Errorf("after the certificate: %+v", d)
	}
	if n := len(e.Devices()); n != 1 {
		t.Errorf("%d devices", n)
	}

	if _, err := through.Get(web.URL); err == nil {
		t.Fatal("accepted without the root")
	}
	until(t, func() bool { return e.Devices()[0].Refused == "127.0.0.1" })
	if e.Devices()[0].HTTPS {
		t.Error("trusted too early")
	}
	pool := x509.NewCertPool()
	pool.AddCert(root.Cert)
	if _, _, body = get(client(e.Shared(), pool), web.URL, iPhone, ""); body != "secret" {
		t.Errorf("got %q", body)
	}
	if !e.Devices()[0].HTTPS {
		t.Error("HTTPS is not seen")
	}
	if err := e.Share(""); err != nil || len(e.Devices()) != 0 {
		t.Errorf("after the end: %v, %v", err, e.Devices())
	}
}

func until(t *testing.T, ok func() bool) {
	t.Helper()
	for end := time.Now().Add(5 * time.Second); !ok(); time.Sleep(10 * time.Millisecond) {
		if time.Now().After(end) {
			t.Fatal("never happened")
		}
	}
}
