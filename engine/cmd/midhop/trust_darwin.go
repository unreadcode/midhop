package main

import (
	"crypto/sha1"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"

	"midhop/internal/ca"
)

func security(args ...string) error {
	c := exec.Command("/usr/bin/security", args...)
	c.Stdin, c.Stdout, c.Stderr = os.Stdin, os.Stdout, os.Stderr
	return c.Run()
}

func trust(c *ca.CA) error {
	h, err := os.UserHomeDir()
	if err != nil {
		return err
	}
	return security("add-trusted-cert", "-r", "trustRoot", "-k", filepath.Join(h, "Library/Keychains/login.keychain-db"), c.Path)
}

func untrust(c *ca.CA) error {
	_ = security("remove-trusted-cert", c.Path)
	return security("delete-certificate", "-Z", fmt.Sprintf("%X", sha1.Sum(c.Cert.Raw)))
}
