package ca

import (
	"errors"
	"syscall"
	"unsafe"
)

var (
	crypt32       = syscall.NewLazyDLL("crypt32.dll")
	kernel32      = syscall.NewLazyDLL("kernel32.dll")
	procProtect   = crypt32.NewProc("CryptProtectData")
	procUnprotect = crypt32.NewProc("CryptUnprotectData")
	procLocalFree = kernel32.NewProc("LocalFree")
)

type blob struct {
	n uint32
	p *byte
}

func dpapi(p *syscall.LazyProc, b []byte) ([]byte, error) {
	if len(b) == 0 {
		return nil, errors.New("empty data")
	}
	in, out := blob{uint32(len(b)), &b[0]}, blob{}
	const uiForbidden = 1
	r, _, err := p.Call(uintptr(unsafe.Pointer(&in)), 0, 0, 0, 0, uiForbidden, uintptr(unsafe.Pointer(&out)))
	if r == 0 {
		return nil, err
	}
	defer procLocalFree.Call(uintptr(unsafe.Pointer(out.p)))
	return append([]byte(nil), unsafe.Slice(out.p, out.n)...), nil
}

func seal(b []byte) ([]byte, error)   { return dpapi(procProtect, b) }
func unseal(b []byte) ([]byte, error) { return dpapi(procUnprotect, b) }
