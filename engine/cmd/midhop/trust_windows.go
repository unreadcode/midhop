package main

import (
	"fmt"
	"os"
	"os/exec"

	"midhop/internal/ca"
)

func certutil(args ...string) error {
	c := exec.Command("certutil", args...)
	c.Stdout, c.Stderr = os.Stdout, os.Stderr
	return c.Run()
}

func trust(c *ca.CA) error { return certutil("-user", "-addstore", "Root", c.Path) }
func untrust(c *ca.CA) error {
	return certutil("-user", "-delstore", "Root", fmt.Sprintf("%x", c.Cert.SerialNumber))
}
