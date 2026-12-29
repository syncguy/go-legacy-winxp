// Test-only bridge, copied to candidate GOROOT as *_test.go. No production build uses it.
package windows

import "syscall"

func LegacyRNGABISetProc(p *syscall.LazyProc) func() {
    old := procSystemFunction036
    procSystemFunction036 = p
    return func() { procSystemFunction036 = old }
}
