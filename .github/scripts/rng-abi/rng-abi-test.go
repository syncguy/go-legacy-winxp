// Copied into the candidate GOROOT as *_test.go by qualification CI.
// Exercise the regenerated wrapper with a deterministic synthetic DLL.
package windows_test

import (
	"bytes"
	"internal/syscall/windows"
	"os"
	"syscall"
	"testing"
	"unsafe"
)

func TestLegacyRNGABI(t *testing.T) {
	dllPath := os.Getenv("LEGACY_RNG_SHIM")
	if dllPath == "" {
		t.Fatal("missing absolute synthetic shim path")
	}
	dll := syscall.NewLazyDLL(dllPath)
	for _, tc := range []struct {
		name string
		raw uintptr
		lastError syscall.Errno
		success bool
	}{
		{"FailZero", 0, 0, false},
		{"FailZeroError", 0, syscall.ERROR_ACCESS_DENIED, false},
		{"FailUpper", 0x100, 0, false},
		{"FailUpperError", 0x100, syscall.ERROR_ACCESS_DENIED, false},
		{"Success", 1, 0, true},
		{"SuccessUpper", 0x101, 0, true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			proc := dll.NewProc(tc.name)
			rawBuf := bytes.Repeat([]byte{0xA5}, 32)
			raw, _, last := syscall.SyscallN(proc.Addr(), uintptr(unsafe.Pointer(&rawBuf[0])), uintptr(len(rawBuf)))
			if raw != tc.raw || last != tc.lastError {
				t.Fatalf("shim control: got raw=%#x last=%v; want raw=%#x last=%v", raw, last, tc.raw, tc.lastError)
			}
			expectedByte := byte(0xA5)
			var wantErr error
			if tc.success {
				expectedByte = 0x5A
			} else if tc.lastError == 0 {
				wantErr = syscall.EINVAL
			} else {
				wantErr = tc.lastError
			}
			wantBuf := bytes.Repeat([]byte{expectedByte}, len(rawBuf))
			if !bytes.Equal(rawBuf, wantBuf) {
				t.Fatal("raw shim writes differ from control")
			}
			restore := windows.LegacyRNGABISetProc(proc)
			defer restore()
			buf := bytes.Repeat([]byte{0xA5}, 32)
			err := windows.RtlGenRandom(buf)
			if err != wantErr {
				t.Fatalf("wrapper result: raw=%#x got err=%v; want err=%v", raw, err, wantErr)
			}
			if !bytes.Equal(buf, wantBuf) {
				t.Fatal("wrapper buffer differs from control")
			}
			t.Logf("ABI_PASS name=%s raw=%#x err=%v", tc.name, raw, err)
		})
	}
}
