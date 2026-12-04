// Forced include for Windows (MinGW via zig cc): the POSIX calls TVScript.c uses.
#ifdef _WIN32
#ifndef YX_WIN_COMPAT_H
#define YX_WIN_COMPAT_H
#include <time.h>
#include <windows.h>
#ifndef CLOCK_MONOTONIC
#define CLOCK_MONOTONIC 1
#endif
static inline int yx_clock_gettime(int clock, struct timespec *value) {
    (void)clock;
    LARGE_INTEGER frequency, counter;
    QueryPerformanceFrequency(&frequency); QueryPerformanceCounter(&counter);
    value->tv_sec = (time_t)(counter.QuadPart / frequency.QuadPart);
    value->tv_nsec = (long)((counter.QuadPart % frequency.QuadPart) * 1000000000LL / frequency.QuadPart);
    return 0;
}
#define clock_gettime(clock, value) yx_clock_gettime(clock, value)
#endif
#endif
