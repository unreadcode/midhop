//go:build !darwin && !windows

package main

import (
	"errors"

	"tapira/internal/ca"
)

func trust(c *ca.CA) error {
	return errors.New("add " + c.Path + " to your distribution's trust store by hand")
}
func untrust(c *ca.CA) error {
	return errors.New("remove the certificate from your distribution's trust store by hand")
}
