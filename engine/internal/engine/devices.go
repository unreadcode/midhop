package engine

import (
	"bytes"
	_ "embed"
	"fmt"
	"html/template"
	"net"
	"net/http"
	"slices"
	"strings"
	"time"
)

// Device is another device that found its way here, and how far it got.
type Device struct {
	IP      string    `json:"ip"`
	Name    string    `json:"name"`    // "iPhone", "iPad", "Android" or ""
	Page    bool      `json:"page"`    // opened the page with the steps
	Cert    bool      `json:"cert"`    // downloaded the certificate
	Proxied bool      `json:"proxied"` // sent something through the proxy
	HTTPS   bool      `json:"https"`   // accepted the certificate at least once
	Refused string    `json:"refused"` // the last host for which it did not
	Seen    time.Time `json:"seen"`
}

const maxDevices = 32

// CertPath is where other devices download the root certificate.
const CertPath = "/tapira.crt"

// Devices returns those that came in since the address was shared, the latest
// first.
func (e *Engine) Devices() []Device {
	e.mu.Lock()
	defer e.mu.Unlock()
	out := make([]Device, 0, len(e.devices))
	for _, d := range e.devices {
		out = append(out, *d)
	}
	slices.SortFunc(out, func(a, b Device) int { return b.Seen.Compare(a.Seen) })
	return out
}

// fromAfar reports whether the connection came in at an address that other
// devices can reach.
func (s *session) fromAfar() bool {
	a, ok := s.conn.LocalAddr().(*net.TCPAddr)
	return ok && !a.IP.IsLoopback()
}

// note keeps what a device has done. Programs on this machine do not count.
func (s *session) note(change func(*Device)) {
	if !s.fromAfar() {
		return
	}
	ip, _, _ := net.SplitHostPort(s.client)
	e := s.e
	e.mu.Lock()
	defer e.mu.Unlock()
	d := e.devices[ip]
	if d == nil {
		if len(e.devices) >= maxDevices {
			var oldest *Device
			for _, o := range e.devices {
				if oldest == nil || o.Seen.Before(oldest.Seen) {
					oldest = o
				}
			}
			delete(e.devices, oldest.IP)
		}
		if e.devices == nil {
			e.devices = map[string]*Device{}
		}
		d = &Device{IP: ip}
		e.devices[ip] = d
	}
	d.Seen = time.Now()
	change(d)
}

func deviceName(agent string) string {
	for _, name := range []string{"iPhone", "iPad", "Android"} {
		if strings.Contains(agent, name) {
			return name
		}
	}
	return ""
}

//go:embed device.html
var devicePage string

var deviceTemplate = template.Must(template.New("").Parse(devicePage))

// welcome answers a device that opens the address of the proxy itself: a page
// with the steps, and the certificate. It reports whether there was an answer.
func (s *session) welcome(req *http.Request) bool {
	if !s.fromAfar() || s.e.CA == nil || req.Method != http.MethodGet && req.Method != http.MethodHead {
		return false
	}
	name := deviceName(req.UserAgent())
	var kind string
	var body []byte
	switch req.URL.Path {
	case CertPath:
		// Phones offer to install this type. It is the public half.
		kind, body = "application/x-x509-ca-cert", s.e.CA.Cert.Raw
	case "/":
		host, prt, _ := net.SplitHostPort(s.conn.LocalAddr().String())
		var b bytes.Buffer
		if err := deviceTemplate.Execute(&b, map[string]any{
			"Lang": pageLanguage(req.Header.Get("Accept-Language")), "Device": name, "Host": host, "Port": prt,
			"Cert": CertPath, "Name": s.e.CA.Cert.Subject.CommonName,
		}); err != nil {
			s.e.Log.Printf("device page: %v", err)
			return false
		}
		kind, body = "text/html; charset=utf-8", b.Bytes()
	default:
		return false
	}
	if req.Method == http.MethodGet {
		s.note(func(d *Device) {
			d.Page = true
			d.Cert = d.Cert || req.URL.Path == CertPath
			if name != "" {
				d.Name = name
			}
		})
	}
	fmt.Fprintf(s.conn, "HTTP/1.1 200 OK\r\nContent-Type: %s\r\nContent-Length: %d\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\n\r\n", kind, len(body))
	if req.Method == http.MethodGet {
		_, _ = s.conn.Write(body)
	}
	return true
}

// pageLanguage picks one of the languages of the app.
func pageLanguage(accept string) string {
	for _, l := range strings.Split(strings.ToLower(accept), ",") {
		l, _, _ = strings.Cut(strings.TrimSpace(l), ";")
		switch {
		case strings.HasPrefix(l, "zh-hant"), strings.HasPrefix(l, "zh-tw"), strings.HasPrefix(l, "zh-hk"), strings.HasPrefix(l, "zh-mo"):
			return "zh-Hant"
		case strings.HasPrefix(l, "zh"):
			return "zh-Hans"
		case strings.HasPrefix(l, "en"):
			return "en"
		}
	}
	return "en"
}
