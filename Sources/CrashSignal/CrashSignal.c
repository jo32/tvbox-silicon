#include "CrashSignal.h"
#include <dlfcn.h>
#include <fcntl.h>
#include <mach/mach.h>
#include <pthread.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdint.h>
#include <string.h>
#include <sys/ucontext.h>
#include <unistd.h>

// The handler runs in whatever state the crash left: no allocation, no locks, only write(2), until the last step.

static const int kinds[] = {SIGSEGV, SIGBUS, SIGABRT, SIGILL, SIGTRAP, SIGFPE};
enum { kindCount = sizeof(kinds) / sizeof(kinds[0]), frameLimit = 64 };
static struct sigaction before[kindCount];
static char file[1024], first[256];
static atomic_flag taken = ATOMIC_FLAG_INIT;

static void put(int fd, const char *text) { (void)!write(fd, text, strlen(text)); }
static void putHex(int fd, uintptr_t value) {
    char text[2 + 2 * sizeof(value)], *at = text + sizeof(text);
    do { *--at = "0123456789abcdef"[value & 15]; value >>= 4; } while (value);
    *--at = 'x'; *--at = '0';
    (void)!write(fd, at, (size_t)(text + sizeof(text) - at));
}

/// Where the thread was, innermost first, by its frame pointers, never reading outside its own stack.
static int walk(const ucontext_t *context, uintptr_t *frames) {
    int count = 0;
    uintptr_t fp = 0;
#if defined(__arm64__)
    const uintptr_t mask = ((uintptr_t)1 << 47) - 1; // A signed return address keeps its signature above this.
    frames[count++] = (uintptr_t)arm_thread_state64_get_pc(context->uc_mcontext->__ss) & mask;
    frames[count++] = (uintptr_t)arm_thread_state64_get_lr(context->uc_mcontext->__ss) & mask;
    fp = (uintptr_t)arm_thread_state64_get_fp(context->uc_mcontext->__ss);
#elif defined(__x86_64__)
    const uintptr_t mask = UINTPTR_MAX;
    frames[count++] = (uintptr_t)context->uc_mcontext->__ss.__rip;
    fp = (uintptr_t)context->uc_mcontext->__ss.__rbp;
#else
    return 0;
#endif
    const uintptr_t top = (uintptr_t)pthread_get_stackaddr_np(pthread_self());
    const uintptr_t bottom = top - pthread_get_stacksize_np(pthread_self());
    while (count < frameLimit && fp >= bottom && fp + 2 * sizeof(uintptr_t) <= top && fp % sizeof(uintptr_t) == 0) {
        const uintptr_t *pair = (const uintptr_t *)fp;
        const uintptr_t caller = pair[1] & mask;
        if (!caller) break;
        // The link register is often the first return address again.
        if (caller != frames[count - 1]) frames[count++] = caller;
        if (pair[0] <= fp) break;
        fp = pair[0];
    }
    return count;
}

static void handle(int kind, siginfo_t *info, void *context) {
    // A second one (another thread's, or one inside this handler) is only let through.
    if (atomic_flag_test_and_set(&taken)) { signal(kind, SIG_DFL); return; }
    const int fd = open(file, O_WRONLY | O_CREAT | O_TRUNC, 0600);
    if (fd >= 0) {
        uintptr_t frames[frameLimit];
        const int count = context ? walk((const ucontext_t *)context, frames) : 0;
        put(fd, first);
        put(fd, "\nsignal "); putHex(fd, (uintptr_t)kind);
        put(fd, "\naddress "); putHex(fd, info ? (uintptr_t)info->si_addr : 0);
        put(fd, pthread_main_np() ? "\nthread main\n" : "\nthread other\n");
        // Naming a frame's binary may wait for a lock the crash holds: the alarm ends the app then, with the rest kept.
        signal(SIGALRM, SIG_DFL);
        alarm(3);
        for (int index = 0; index < count; index++) {
            Dl_info image;
            if (dladdr((const void *)frames[index], &image) && image.dli_fbase && image.dli_fname) {
                const char *slash = strrchr(image.dli_fname, '/');
                put(fd, slash ? slash + 1 : image.dli_fname); put(fd, "+");
                putHex(fd, frames[index] - (uintptr_t)image.dli_fbase);
            } else {
                put(fd, "?+"); putHex(fd, frames[index]);
            }
            put(fd, "\n");
        }
        close(fd);
        alarm(0);
    }
    // Back to what was there: returning runs the same instruction again, and abort() raises its signal again.
    for (int index = 0; index < kindCount; index++) sigaction(kinds[index], &before[index], NULL);
}

void crash_signal_install(const char *path, const char *origin) {
    static atomic_flag installed = ATOMIC_FLAG_INIT;
    if (!path || strlen(path) >= sizeof(file) || atomic_flag_test_and_set(&installed)) return;
    strlcpy(file, path, sizeof(file));
    strlcpy(first, origin ? origin : "", sizeof(first));
    struct sigaction action;
    memset(&action, 0, sizeof(action));
    action.sa_sigaction = handle;
    action.sa_flags = SA_SIGINFO | SA_ONSTACK;
    sigemptyset(&action.sa_mask);
    for (int index = 0; index < kindCount; index++) sigaction(kinds[index], &action, &before[index]);
}
