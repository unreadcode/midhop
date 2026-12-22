//go:build !windows

package ca

// The key file is protected by file mode 0600 in a 0700 directory. It is not
// kept in the macOS keychain: an ad-hoc signed binary has no stable identity,
// so every upgrade could prompt again.
func seal(b []byte) ([]byte, error)   { return b, nil }
func unseal(b []byte) ([]byte, error) { return b, nil }
