package main

import (
	"os"
	"os/exec"
	"syscall"
)

// detach keeps the guardian alive when the console closes or when the job
// that holds the engine is killed.
func detach(c *exec.Cmd) {
	const newProcessGroup, noWindow = 0x200, 0x08000000
	c.SysProcAttr = &syscall.SysProcAttr{CreationFlags: newProcessGroup | noWindow}
}

var stopSignals = []os.Signal{os.Interrupt, syscall.SIGTERM}

func exitCode(s *os.ProcessState) int { return s.ExitCode() }
