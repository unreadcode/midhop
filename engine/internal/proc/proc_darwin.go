package proc

import (
	"bytes"
	"encoding/binary"
	"syscall"
	"unsafe"
)

const supported = true

// Numbers from <sys/syscall.h>, <sys/proc_info.h> and <sys/socketvar.h>. They
// are part of the kernel's stable interface; netstat relies on the same ones.
const (
	sysProcInfo     = 336
	sysSysctlByName = 274

	callPIDInfo = 2
	pidPathInfo = 11

	kindSocket = 0x001 // struct xsocket_n
	kindInpcb  = 0x010 // struct xinpcb_n

	inpcbRemotePort = 16
	inpcbLocalPort  = 18
	socketLastPID   = 68
	socketOnBehalf  = 72 // set when a system service connects for another program
)

func sysctl(name string) []byte {
	n, err := syscall.BytePtrFromString(name)
	if err != nil {
		return nil
	}
	for range 3 {
		var size uintptr
		if _, _, e := syscall.Syscall6(sysSysctlByName, uintptr(unsafe.Pointer(n)), uintptr(len(name)), 0, uintptr(unsafe.Pointer(&size)), 0, 0); e != 0 {
			return nil
		}
		size += size/4 + 4096 // it may grow until the next call
		b := make([]byte, size)
		_, _, e := syscall.Syscall6(sysSysctlByName, uintptr(unsafe.Pointer(n)), uintptr(len(name)), uintptr(unsafe.Pointer(&b[0])), uintptr(unsafe.Pointer(&size)), 0, 0)
		if e == 0 {
			return b[:size]
		}
		if e != syscall.ENOMEM {
			return nil
		}
	}
	return nil
}

// owners reads the TCP table: a series of items, each with its length and
// kind, where the ones about a socket follow the one with its ports.
func owners() map[pair]int {
	b := sysctl("net.inet.tcp.pcblist_n")
	out := map[pair]int{}
	var p pair
	for len(b) >= 8 {
		n := int(binary.LittleEndian.Uint32(b))
		if n < 8 || n > len(b) {
			break
		}
		item := b[:n]
		switch binary.LittleEndian.Uint32(b[4:]) {
		case kindInpcb:
			if n >= inpcbLocalPort+2 {
				p = pair{local: binary.BigEndian.Uint16(item[inpcbLocalPort:]), remote: binary.BigEndian.Uint16(item[inpcbRemotePort:])}
			}
		case kindSocket:
			if n >= socketOnBehalf+4 && p.remote != 0 {
				pid := int32(binary.LittleEndian.Uint32(item[socketOnBehalf:]))
				if pid <= 0 {
					pid = int32(binary.LittleEndian.Uint32(item[socketLastPID:]))
				}
				out[p] = int(pid)
			}
		}
		b = b[min((n+7)&^7, len(b)):]
	}
	return out
}

func executable(pid int) string {
	b := make([]byte, 4096) // PROC_PIDPATHINFO_MAXSIZE
	_, _, e := syscall.Syscall6(sysProcInfo, callPIDInfo, uintptr(pid), pidPathInfo, 0, uintptr(unsafe.Pointer(&b[0])), uintptr(len(b)))
	if e != 0 {
		return ""
	}
	s, _, _ := bytes.Cut(b, []byte{0})
	return string(s)
}
