// Package runenv builds the environment of a program started with "tapira run".
package runenv

import (
	"bytes"
	"encoding/pem"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strings"

	"tapira/internal/home"
)

// replaces lists variables that make a program trust only the given file, so
// they must point at a bundle that also holds the public roots.
var replaces = []string{
	"SSL_CERT_FILE", "CURL_CA_BUNDLE", "REQUESTS_CA_BUNDLE", "GIT_SSL_CAINFO",
	"PIP_CERT", "AWS_CA_BUNDLE", "CARGO_HTTP_CAINFO", "NIX_SSL_CERT_FILE",
	"GRPC_DEFAULT_SSL_ROOTS_FILE_PATH",
}

// adds lists variables whose file is trusted on top of the built-in roots.
var adds = []string{"NODE_EXTRA_CA_CERTS", "DENO_CERT"}

// proxies lists the proxy variables. curl reads http_proxy in lower case only.
var proxies = []string{"HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "http_proxy", "https_proxy", "all_proxy"}

// NoProxy returns the caller's bypass rules. The child must not see them, or
// it would skip the engine; the engine applies them to the upstream instead.
func NoProxy() []string {
	v := os.Getenv("NO_PROXY")
	if v == "" {
		v = os.Getenv("no_proxy")
	}
	return strings.FieldsFunc(v, func(r rune) bool { return r == ',' || r == ' ' })
}

// Upstream returns the caller's own proxy, if any.
func Upstream() string {
	for _, k := range []string{"HTTPS_PROXY", "https_proxy", "ALL_PROXY", "all_proxy", "HTTP_PROXY", "http_proxy"} {
		if v := os.Getenv(k); v != "" {
			return v
		}
	}
	return ""
}

// Build writes the certificate bundles into dir and returns the environment.
func Build(dir, addr string, rootPEM []byte) ([]string, error) {
	roots, err := systemRoots()
	if err != nil {
		return nil, fmt.Errorf("read system certificates: %w", err)
	}
	extra := [][]byte{rootPEM}
	for _, k := range append(append([]string{}, replaces...), adds...) {
		if p := os.Getenv(k); p != "" {
			if b, err := os.ReadFile(p); err == nil {
				extra = append(extra, b)
			}
		}
	}
	bundle, add := filepath.Join(dir, "bundle.pem"), filepath.Join(dir, "extra.pem")
	if err := home.WriteAtomic(bundle, merge(append(extra, roots))); err != nil {
		return nil, err
	}
	if err := home.WriteAtomic(add, merge(extra)); err != nil {
		return nil, err
	}
	set := map[string]string{"NODE_USE_ENV_PROXY": "1", "NO_PROXY": "", "no_proxy": "", "TAPIRA_PROXY": addr}
	for _, k := range proxies {
		set[k] = "http://" + addr
	}
	for _, k := range replaces {
		set[k] = bundle
	}
	for _, k := range adds {
		set[k] = add
	}
	return apply(os.Environ(), set), nil
}

func apply(env []string, set map[string]string) []string {
	fold := func(s string) string {
		if runtime.GOOS == "windows" { // names ignore case there
			return strings.ToUpper(s)
		}
		return s
	}
	drop := map[string]bool{}
	for k := range set {
		drop[fold(k)] = true
	}
	out := make([]string, 0, len(env)+len(set))
	for _, kv := range env {
		if k, _, _ := strings.Cut(kv, "="); !drop[fold(k)] {
			out = append(out, kv)
		}
	}
	seen := map[string]bool{}
	for k, v := range set {
		if !seen[fold(k)] {
			seen[fold(k)] = true
			out = append(out, k+"="+v)
		}
	}
	return out
}

// merge concatenates PEM certificates without duplicates.
func merge(files [][]byte) []byte {
	var out bytes.Buffer
	seen := map[string]bool{}
	for _, f := range files {
		for {
			var b *pem.Block
			if b, f = pem.Decode(f); b == nil {
				break
			}
			if b.Type == "CERTIFICATE" && !seen[string(b.Bytes)] {
				seen[string(b.Bytes)] = true
				_ = pem.Encode(&out, &pem.Block{Type: b.Type, Bytes: b.Bytes})
			}
		}
	}
	return out.Bytes()
}
