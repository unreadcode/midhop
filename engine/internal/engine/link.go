package engine

import (
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/hex"
	"errors"
	"net"
	"slices"
	"strings"
	"time"

	"tapira/internal/capture"
	"tapira/internal/dial"
)

const maxCertNames = 100 // some certificates are for thousands of hosts

func (e *Engine) newLink(c net.Conn) *capture.Link {
	return &capture.Link{ID: e.links.Add(1), At: time.Now(), Local: c.LocalAddr().String()}
}

// greeted adds what the client offers to the link of its connection.
func greeted(l *capture.Link, h *tls.ClientHelloInfo) *capture.Link {
	to := *l
	to.TLS = &capture.TLS{SNI: h.ServerName, ALPN: slices.Clone(h.SupportedProtos)}
	for _, id := range h.CipherSuites {
		// Browsers mix in values without a meaning, so that servers get used
		// to unknown ones (RFC 8701).
		if id&0x0f0f != 0x0a0a || id>>8 != id&0xff {
			to.TLS.Ciphers = append(to.TLS.Ciphers, cipherName(id))
		}
	}
	return &to
}

// otherCiphers are those that clients still offer although crypto/tls does not
// know them, with their names from the IANA registry.
var otherCiphers = map[uint16]string{
	0x0004: "TLS_RSA_WITH_RC4_128_MD5",
	0x0016: "TLS_DHE_RSA_WITH_3DES_EDE_CBC_SHA",
	0x0033: "TLS_DHE_RSA_WITH_AES_128_CBC_SHA",
	0x0039: "TLS_DHE_RSA_WITH_AES_256_CBC_SHA",
	0x003d: "TLS_RSA_WITH_AES_256_CBC_SHA256",
	0x0041: "TLS_RSA_WITH_CAMELLIA_128_CBC_SHA",
	0x0045: "TLS_DHE_RSA_WITH_CAMELLIA_128_CBC_SHA",
	0x0067: "TLS_DHE_RSA_WITH_AES_128_CBC_SHA256",
	0x006b: "TLS_DHE_RSA_WITH_AES_256_CBC_SHA256",
	0x0084: "TLS_RSA_WITH_CAMELLIA_256_CBC_SHA",
	0x0088: "TLS_DHE_RSA_WITH_CAMELLIA_256_CBC_SHA",
	0x009e: "TLS_DHE_RSA_WITH_AES_128_GCM_SHA256",
	0x009f: "TLS_DHE_RSA_WITH_AES_256_GCM_SHA384",
	0x00ba: "TLS_RSA_WITH_CAMELLIA_128_CBC_SHA256",
	0x00be: "TLS_DHE_RSA_WITH_CAMELLIA_128_CBC_SHA256",
	0x00c0: "TLS_RSA_WITH_CAMELLIA_256_CBC_SHA256",
	0x00c4: "TLS_DHE_RSA_WITH_CAMELLIA_256_CBC_SHA256",
	0x00ff: "TLS_EMPTY_RENEGOTIATION_INFO_SCSV",
	0x5600: "TLS_FALLBACK_SCSV",
	0xc008: "TLS_ECDHE_ECDSA_WITH_3DES_EDE_CBC_SHA",
	0xc024: "TLS_ECDHE_ECDSA_WITH_AES_256_CBC_SHA384",
	0xc028: "TLS_ECDHE_RSA_WITH_AES_256_CBC_SHA384",
	0xccaa: "TLS_DHE_RSA_WITH_CHACHA20_POLY1305_SHA256",
}

func cipherName(id uint16) string {
	if name := otherCiphers[id]; name != "" {
		return name
	}
	return tls.CipherSuiteName(id)
}

// noteServer records where a request is sent to, and on which connection.
func (e *Engine) noteServer(tx *capture.Tx, l *capture.Link, addr string, c net.Conn) {
	noteSetup(tx, c)
	up := e.Dialer.Route(addr)
	to := *l
	to.Out = c.LocalAddr().String()
	if t, ok := c.(*tls.Conn); ok {
		st, both := t.ConnectionState(), capture.TLS{}
		if l.TLS != nil {
			both = *l.TLS
		}
		both.Version, both.Cipher, both.Proto = tls.VersionName(st.Version), tls.CipherSuiteName(st.CipherSuite), st.NegotiatedProtocol
		both.Asked, both.Sent = identified(t)
		if len(st.PeerCertificates) > 0 {
			both.Cert = describe(st.PeerCertificates[0])
		}
		to.TLS = &both
	}
	tx.Edit(func(r *capture.Record) {
		r.Link = &to
		if up != nil {
			r.Server, r.Via = "", up.Host
		} else {
			r.Server, r.Via = c.RemoteAddr().String(), ""
		}
	})
}

// noteSetup records how the connection came about, or that it was there.
func noteSetup(tx *capture.Tx, c net.Conn) {
	if t, ok := c.(*tls.Conn); ok {
		c = t.NetConn()
	}
	if h, ok := c.(*helloConn); ok {
		c = h.Conn
	}
	dc, ok := c.(*dial.Conn)
	if !ok {
		return
	}
	times, first := dc.Take()
	tx.Edit(func(r *capture.Record) {
		if r.Setup, r.Reused = nil, !first; first {
			r.Setup = setup(r, times)
		}
	})
}

// noteFailure records how long it was tried to connect.
func noteFailure(tx *capture.Tx, err error) {
	var de *dial.Error
	if errors.As(err, &de) {
		tx.Edit(func(r *capture.Record) { r.Setup, r.Reused = setup(r, de.Times), false })
	}
}

func setup(r *capture.Record, t dial.Times) *capture.Setup {
	return &capture.Setup{At: t.Start.Sub(r.Start).Microseconds(), DNS: t.DNS.Microseconds(),
		Connect: t.Connect.Microseconds(), Tunnel: t.Tunnel.Microseconds(), TLS: t.TLS.Microseconds()}
}

func describe(c *x509.Certificate) *capture.Cert {
	name := func(n pkix.Name) capture.CertName {
		text := func(parts []string) string { return strings.Join(parts, ", ") }
		return capture.CertName{Common: n.CommonName, Country: text(n.Country), State: text(n.Province),
			Locality: text(n.Locality), Org: text(n.Organization), Unit: text(n.OrganizationalUnit)}
	}
	sum := sha256.Sum256(c.Raw)
	d := &capture.Cert{Subject: name(c.Subject), Issuer: name(c.Issuer), Names: slices.Clone(c.DNSNames),
		NotBefore: c.NotBefore, NotAfter: c.NotAfter, Serial: c.SerialNumber.Text(16),
		Algorithm: c.SignatureAlgorithm.String(), SHA256: hex.EncodeToString(sum[:])}
	for _, ip := range c.IPAddresses {
		d.Names = append(d.Names, ip.String())
	}
	if len(d.Names) > maxCertNames {
		d.Names = d.Names[:maxCertNames]
	}
	return d
}
