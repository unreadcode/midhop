package capture

import "time"

// Link is what carried a request: the client's connection, and the one it
// went out on. It is shared by the requests of a connection, so it must not
// be changed once a record has it.
type Link struct {
	ID    int64     `json:"id"` // counts the connections of clients
	At    time.Time `json:"at"`
	Local string    `json:"local"`         // where the client connected to
	Out   string    `json:"out,omitempty"` // this end of the connection to the server or the upstream
	TLS   *TLS      `json:"tls,omitempty"`
}

// Setup is how long it took to connect to the server, in microseconds. Only
// the first request on a connection has it. At counts from the start of the
// request, and is negative if the connection was made before: a client that
// uses the proxy for HTTPS asks for that first.
type Setup struct {
	At      int64 `json:"at_us"`
	DNS     int64 `json:"dns_us,omitempty"`
	Connect int64 `json:"connect_us"`
	Tunnel  int64 `json:"tunnel_us,omitempty"` // until the upstream proxy had connected
	TLS     int64 `json:"tls_us,omitempty"`
}

// Total is the time that all steps took.
func (s *Setup) Total() int64 { return s.DNS + s.Connect + s.Tunnel + s.TLS }

// TLS tells what the client offered, and what was agreed on with it and with
// the server. These are two connections.
type TLS struct {
	SNI           string   `json:"sni,omitempty"`
	ALPN          []string `json:"alpn,omitempty"`
	Ciphers       []string `json:"ciphers,omitempty"`
	ClientVersion string   `json:"client_version,omitempty"`
	ClientCipher  string   `json:"client_cipher,omitempty"`

	Version string `json:"version,omitempty"`
	Cipher  string `json:"cipher,omitempty"`
	Proto   string `json:"proto,omitempty"`
	Cert    *Cert  `json:"cert,omitempty"`
	Asked   bool   `json:"asked,omitempty"` // the server asked for a client certificate
	Sent    string `json:"sent,omitempty"`  // the subject of the one it got
}

// Cert is the server's own certificate, not the one that the client was shown.
type Cert struct {
	Subject   CertName  `json:"subject"`
	Issuer    CertName  `json:"issuer"`
	Names     []string  `json:"names,omitempty"` // hosts and addresses that it is for
	NotBefore time.Time `json:"not_before"`
	NotAfter  time.Time `json:"not_after"`
	Serial    string    `json:"serial"`
	Algorithm string    `json:"algorithm"`
	SHA256    string    `json:"sha256"`
}

// CertName has the usual parts of a distinguished name.
type CertName struct {
	Common   string `json:"cn,omitempty"`
	Country  string `json:"c,omitempty"`
	State    string `json:"st,omitempty"`
	Locality string `json:"l,omitempty"`
	Org      string `json:"o,omitempty"`
	Unit     string `json:"ou,omitempty"`
}
