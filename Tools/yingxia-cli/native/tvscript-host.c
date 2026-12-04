// yx-tvscript: the app's QuickJS bridge (Vendor/QuickJS/TVScript.c, QuickJS-ng 0.17 with the app's patches)
// as a desktop process, so `yingxia --device iphone` runs JavaScript spiders on the iPhone's engine with
// the iPhone's memory, stack and time limits. The CLI answers `__host` calls the way ScriptBridge does on the device.
//
// Frames: a header line, then exactly <len> raw bytes.
//   CLI → helper   "M <seconds> <nameLen> <sourceLen>\n" name source   evaluate an ES module (tv_script_module)
//                  "C <seconds> <len>\n" expression                   evaluate and settle (tv_script_call)
//   helper → CLI   "R <len>\n" text      the answer (len -1: none)
//                  "H <opLen> <argLen>\n" op argument   a __host call; the CLI replies "A <len>\n" bytes (-1: null)
// Usage: yx-tvscript <memory bytes> <stack bytes>
#include "TVScript.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef _WIN32
#include <windows.h>
#include <io.h>
#include <fcntl.h>
#else
#include <pthread.h>
#endif

static FILE *in, *out;

static int read_exact(char *buffer, long length) {
    long done = 0;
    while (done < length) {
        size_t got = fread(buffer + done, 1, (size_t)(length - done), in);
        if (got == 0) return 0;
        done += (long)got;
    }
    return 1;
}

static char *read_bytes(long length) {
    if (length < 0) return NULL;
    char *buffer = malloc((size_t)length + 1);
    if (!buffer) { fprintf(stderr, "yx-tvscript: out of memory\n"); exit(3); }
    if (!read_exact(buffer, length)) exit(0);
    buffer[length] = 0;
    return buffer;
}

static void write_frame(const char *tag, const char *text) {
    if (text) { fprintf(out, "%s %ld\n", tag, (long)strlen(text)); fwrite(text, 1, strlen(text), out); }
    else fprintf(out, "%s -1\n", tag);
    fflush(out);
}

static char *host(void *opaque, const char *operation, const char *argument) {
    (void)opaque;
    fprintf(out, "H %ld %ld\n", (long)strlen(operation), (long)strlen(argument));
    fwrite(operation, 1, strlen(operation), out);
    fwrite(argument, 1, strlen(argument), out);
    fflush(out);
    char line[64];
    if (!fgets(line, sizeof line, in)) exit(0);
    long length = -1;
    if (line[0] != 'A' || sscanf(line + 1, "%ld", &length) != 1) { fprintf(stderr, "yx-tvscript: bad answer frame\n"); exit(2); }
    return read_bytes(length); // malloc'd, freed by the bridge; NULL is JavaScript null
}

static size_t memory_limit = 256u << 20, stack_limit = 12u << 20;

static void *serve(void *unused) {
    (void)unused;
    TVScript *script = tv_script_create(NULL, host, memory_limit, stack_limit);
    if (!script) { write_frame("R", "QuickJS could not start"); return NULL; }
    char line[256];
    while (fgets(line, sizeof line, in)) {
        double seconds = 0; long first = 0, second = 0;
        if (line[0] == 'M' && sscanf(line + 1, "%lf %ld %ld", &seconds, &first, &second) == 3) {
            char *name = read_bytes(first), *source = read_bytes(second);
            char *error = tv_script_module(script, name, source, seconds);
            write_frame("R", error);
            free(error); free(name); free(source);
        } else if (line[0] == 'C' && sscanf(line + 1, "%lf %ld", &seconds, &first) == 2) {
            char *expression = read_bytes(first);
            char *answer = tv_script_call(script, expression, seconds);
            write_frame("R", answer);
            free(answer); free(expression);
        } else if (line[0] == 'Q') break;
        else { fprintf(stderr, "yx-tvscript: bad command frame\n"); break; }
    }
    tv_script_free(script);
    return NULL;
}

#ifdef _WIN32
static DWORD WINAPI serve_thread(LPVOID unused) { serve(unused); return 0; }
#endif

int main(int argc, char **argv) {
    if (argc > 1) memory_limit = (size_t)strtoull(argv[1], NULL, 10);
    if (argc > 2) stack_limit = (size_t)strtoull(argv[2], NULL, 10);
    in = stdin; out = stdout;
#ifdef _WIN32
    _setmode(_fileno(stdin), _O_BINARY);
    _setmode(_fileno(stdout), _O_BINARY);
    // The app runs each VM on a thread with a 16 MB stack (ScriptThread); deep cheerio recursion needs it.
    HANDLE thread = CreateThread(NULL, 16u << 20, serve_thread, NULL, STACK_SIZE_PARAM_IS_A_RESERVATION, NULL);
    if (!thread) return 1;
    WaitForSingleObject(thread, INFINITE);
#else
    pthread_attr_t attributes;
    pthread_attr_init(&attributes);
    pthread_attr_setstacksize(&attributes, 16u << 20);
    pthread_t thread;
    if (pthread_create(&thread, &attributes, serve, NULL) != 0) return 1;
    pthread_join(thread, NULL);
#endif
    return 0;
}
