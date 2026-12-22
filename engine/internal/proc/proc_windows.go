package proc

import (
	"encoding/binary"
	"path/filepath"
	"syscall"
	"unsafe"
)

const supported = true

var (
	getTable  = syscall.NewLazyDLL("iphlpapi.dll").NewProc("GetExtendedTcpTable")
	imageName = syscall.NewLazyDLL("kernel32.dll").NewProc("QueryFullProcessImageNameW")
)

const (
	afInet, afInet6      = 2, 23
	tableOwnerConnected  = 4 // TCP_TABLE_OWNER_PID_CONNECTIONS
	insufficientBuffer   = 122
	queryLimitedInfo     = 0x1000
	rowSize4, rowSize6   = 24, 56
	localPort4, remPort4 = 8, 16
	localPort6, remPort6 = 20, 44
	pid4, pid6           = 20, 52
)

func table(family uintptr) []byte {
	size := uint32(64 << 10)
	for range 4 {
		b := make([]byte, size)
		r, _, _ := getTable.Call(uintptr(unsafe.Pointer(&b[0])), uintptr(unsafe.Pointer(&size)), 0, family, tableOwnerConnected, 0)
		if r == 0 {
			return b
		}
		if r != insufficientBuffer {
			return nil
		}
		size += size / 4
	}
	return nil
}

func owners() map[pair]int {
	out := map[pair]int{}
	read := func(b []byte, row, local, remote, pid int) {
		if len(b) < 4 {
			return
		}
		n := int(binary.LittleEndian.Uint32(b))
		for b = b[4:]; n > 0 && len(b) >= row; n, b = n-1, b[row:] {
			p := pair{local: binary.BigEndian.Uint16(b[local:]), remote: binary.BigEndian.Uint16(b[remote:])}
			out[p] = int(binary.LittleEndian.Uint32(b[pid:]))
		}
	}
	read(table(afInet6), rowSize6, localPort6, remPort6, pid6)
	read(table(afInet), rowSize4, localPort4, remPort4, pid4)
	return out
}

func executable(pid int) string {
	h, err := syscall.OpenProcess(queryLimitedInfo, false, uint32(pid))
	if err != nil {
		return ""
	}
	defer syscall.CloseHandle(h)
	b := make([]uint16, 32768)
	n := uint32(len(b))
	if r, _, _ := imageName.Call(uintptr(h), 0, uintptr(unsafe.Pointer(&b[0])), uintptr(unsafe.Pointer(&n))); r == 0 {
		return ""
	}
	return filepath.ToSlash(syscall.UTF16ToString(b[:n]))
}
