/* Deliberately return whole-register values to exercise the BOOLEAN ABI.
 * No real entropy, user inputs, key material, or system DLL replacement. */
#include <windows.h>

__declspec(dllexport) ULONG_PTR WINAPI FailZero(void *buf, ULONG len) {
    (void)buf; (void)len; SetLastError(0); return 0;
}
__declspec(dllexport) ULONG_PTR WINAPI FailZeroError(void *buf, ULONG len) {
    (void)buf; (void)len; SetLastError(ERROR_ACCESS_DENIED); return 0;
}
__declspec(dllexport) ULONG_PTR WINAPI FailUpper(void *buf, ULONG len) {
    (void)buf; (void)len; SetLastError(0); return (ULONG_PTR)0x100;
}
__declspec(dllexport) ULONG_PTR WINAPI FailUpperError(void *buf, ULONG len) {
    (void)buf; (void)len; SetLastError(ERROR_ACCESS_DENIED); return (ULONG_PTR)0x100;
}
static void fill(void *buf, ULONG len) {
    unsigned char *p = (unsigned char *)buf;
    ULONG i;
    for (i = 0; i < len; ++i) p[i] = 0x5A;
}
__declspec(dllexport) ULONG_PTR WINAPI Success(void *buf, ULONG len) {
    fill(buf, len); SetLastError(0); return 1;
}
__declspec(dllexport) ULONG_PTR WINAPI SuccessUpper(void *buf, ULONG len) {
    fill(buf, len); SetLastError(0); return (ULONG_PTR)0x101;
}
