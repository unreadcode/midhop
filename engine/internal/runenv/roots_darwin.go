package runenv

import "os/exec"

func systemRoots() ([]byte, error) {
	out, err := exec.Command("/usr/bin/security", "find-certificate", "-a", "-p",
		"/System/Library/Keychains/SystemRootCertificates.keychain").Output()
	if err != nil {
		return nil, err
	}
	// Roots an administrator added, such as a company CA.
	more, _ := exec.Command("/usr/bin/security", "find-certificate", "-a", "-p", "/Library/Keychains/System.keychain").Output()
	return append(out, more...), nil
}
