package runenv

import (
	"bytes"
	"encoding/pem"
	"syscall"
	"unsafe"
)

func systemRoots() ([]byte, error) {
	name, err := syscall.UTF16PtrFromString("ROOT")
	if err != nil {
		return nil, err
	}
	store, err := syscall.CertOpenSystemStore(0, name)
	if err != nil {
		return nil, err
	}
	defer syscall.CertCloseStore(store, 0)
	var out bytes.Buffer
	var c *syscall.CertContext
	for {
		c, err = syscall.CertEnumCertificatesInStore(store, c)
		if err != nil || c == nil {
			return out.Bytes(), nil // the end of the store is reported as an error
		}
		der := append([]byte(nil), unsafe.Slice(c.EncodedCert, c.Length)...)
		_ = pem.Encode(&out, &pem.Block{Type: "CERTIFICATE", Bytes: der})
	}
}
