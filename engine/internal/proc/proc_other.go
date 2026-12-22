//go:build !darwin && !windows

package proc

const supported = false

func owners() map[pair]int { return nil }

func executable(int) string { return "" }
