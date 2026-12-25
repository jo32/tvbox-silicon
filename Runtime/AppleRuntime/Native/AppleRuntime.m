#import <Foundation/Foundation.h>
#include <signal.h>
#include <jni.h>
#include <limits.h>
#include <stdlib.h>
#include <string.h>
#include <pthread.h>
#include <sys/mman.h>
#include <os/proc.h>
#include <TargetConditionals.h>

// Called from the app's plugin worker threads (several at once for searches), never the UI thread.
// Only VM startup needs a lock; each later call attaches its own thread.
static pthread_mutex_t startLock = PTHREAD_MUTEX_INITIALIZER;
static JavaVM *runtimeVM;
static jclass bootstrap;
static jmethodID requestMethod;
static BOOL failed;
static char *errorResponse(NSDictionary *envelope) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:envelope options:0 error:NULL];
    NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    const char *utf8 = text.UTF8String;
    return utf8 ? strdup(utf8) : NULL;
}
static char *failure(const char *message) { return errorResponse(@{@"error": @(message)}); }
static char *requestFailure(const char *message) { return errorResponse(@{@"error": @(message), @"errorCode": @"embedded_request"}); }
char *TVAppleRuntimeRequest(const char *resourcePath, const char *requestJSON);
unsigned long long TVAppleRuntimeFittedHeap(unsigned long long megabytes, bool (*canReserve)(unsigned long long megabytes));
bool TVAppleRuntimeSpaceFits(unsigned long long megabytes, void *(*reserve)(size_t size), void (*release)(void *space, size_t size));

// Java strings can hold unpaired UTF-16 surrogates (a plugin cutting text inside an emoji), which
// have no UTF-8 form: strdup(NULL) crashed TestFlight build 29 while returning a search response.
// Replace them with U+FFFD, as the Mac host replaces them with '?', so the rest still shows.
static NSString *stringFromJava(const jchar *characters, jsize length) {
    unichar *copy = malloc(((size_t)length + 1) * sizeof(unichar));
    if (!copy) return nil;
    for (jsize i = 0; i < length; i++) {
        unichar c = characters[i];
        if (CFStringIsSurrogateHighCharacter(c) && i + 1 < length && CFStringIsSurrogateLowCharacter(characters[i + 1])) {
            copy[i] = c; copy[i + 1] = characters[i + 1]; i++;
        } else copy[i] = CFStringIsSurrogateHighCharacter(c) || CFStringIsSurrogateLowCharacter(c) ? 0xFFFD : c;
    }
    return [[NSString alloc] initWithCharactersNoCopy:copy length:(NSUInteger)length freeWhenDone:YES];
}

static char *performRequest(JNIEnv *env, const char *requestJSON) {
    NSString *requestText = requestJSON ? [[NSString alloc] initWithUTF8String:requestJSON] : nil;
    if (!requestText || requestText.length > INT_MAX) return requestFailure("The plugin request contains invalid text.");
    NSUInteger length = requestText.length;
    unichar *characters = malloc((length + 1) * sizeof(unichar));
    if (!characters) return requestFailure("Not enough memory to prepare the plugin request.");
    [requestText getCharacters:characters range:NSMakeRange(0,length)];
    jstring input=(*env)->NewString(env,(const jchar *)characters,(jsize)length);
    free(characters);
    if (!input) {
        if ((*env)->ExceptionCheck(env)) { (*env)->ExceptionDescribe(env); (*env)->ExceptionClear(env); }
        return requestFailure("Could not prepare the embedded plugin request. See diagnostic logs.");
    }
    jstring output=(jstring)(*env)->CallStaticObjectMethod(env,bootstrap,requestMethod,input);
    (*env)->DeleteLocalRef(env,input);
    if ((*env)->ExceptionCheck(env)) {
        (*env)->ExceptionDescribe(env); (*env)->ExceptionClear(env);
        if (output) (*env)->DeleteLocalRef(env,output);
        return requestFailure("The embedded plugin request failed. See diagnostic logs.");
    }
    if (!output) return requestFailure("The plugin returned no response.");
    jsize outputLength=(*env)->GetStringLength(env,output);
    const jchar *outputCharacters=(*env)->GetStringChars(env,output,NULL);
    char *result;
    if (outputCharacters) {
        NSString *text=stringFromJava(outputCharacters,outputLength);
        const char *utf8=text.UTF8String;
        result=utf8 ? strdup(utf8) : requestFailure("Could not convert the plugin response to UTF-8.");
        (*env)->ReleaseStringChars(env,output,outputCharacters);
    } else {
        if ((*env)->ExceptionCheck(env)) { (*env)->ExceptionDescribe(env); (*env)->ExceptionClear(env); }
        result=requestFailure("Could not read the embedded plugin response. See diagnostic logs.");
    }
    (*env)->DeleteLocalRef(env,output);
    return result;
}

// The Java heap is sized from what this process may still use, not fixed: iOS kills an app over
// its memory limit, and the limit differs by device. Native code (interpreter, plugins' guard
// libraries, video) needs the rest, so the heap gets about a third, between 384 MB and 1 GB.
static unsigned long long heapLimit(void) {
    unsigned long long available = 0;
#if (TARGET_OS_IOS || TARGET_OS_TV) && !TARGET_OS_SIMULATOR
    // Simulators report no limit; they fall back to a share of the Mac's memory below.
    if (@available(iOS 13.0, tvOS 13.0, *)) available = os_proc_available_memory();
#endif
    if (available == 0) available = NSProcessInfo.processInfo.physicalMemory / 4;
    unsigned long long megabytes = available / 3 / (1024 * 1024);
    if (megabytes < 384) megabytes = 384;
    if (megabytes > 1024) megabytes = 1024;
    return megabytes;
}

// The JVM reserves address space for the whole heap, and later for the 128 MB class space and the first
// 64 MB piece of its other metadata (metaspace), when it starts, and ends the app when it can't ("Could not reserve enough space for ... KB object heap",
// reports 4224f86161ec and, for the metadata, 7392994b6b62: iPhone XRs on iOS 18). iOS gives an app limited address space, which the
// other runtimes (Node, Unicorn) share, so a 3 GB device may not have 384 MB free in one piece.
// Lower the heap in 64 MB steps until all three fit at once; 0 means not even 64 MB does.
bool TVAppleRuntimeSpaceFits(unsigned long long megabytes, void *(*reserve)(size_t size), void (*release)(void *space, size_t size)) {
    const size_t sizes[] = {(size_t)megabytes << 20, (size_t)128 << 20, (size_t)64 << 20};
    enum { count = sizeof(sizes) / sizeof(sizes[0]) };
    void *spaces[count];
    int held = 0;
    while (held < count && (spaces[held] = reserve(sizes[held])) != NULL) held++;
    for (int i = 0; i < held; i++) release(spaces[i], sizes[i]);
    return held == count;
}
static void *reserveSpace(size_t size) {
    void *space = mmap(NULL, size, PROT_NONE, MAP_PRIVATE | MAP_ANON | MAP_NORESERVE, -1, 0);
    return space == MAP_FAILED ? NULL : space;
}
static void releaseSpace(void *space, size_t size) { munmap(space, size); }
static bool canReserveHeap(unsigned long long megabytes) {
    return TVAppleRuntimeSpaceFits(megabytes, reserveSpace, releaseSpace);
}
unsigned long long TVAppleRuntimeFittedHeap(unsigned long long megabytes, bool (*canReserve)(unsigned long long megabytes)) {
    for (; megabytes >= 64; megabytes -= 64) if (canReserve(megabytes)) return megabytes;
    return 0;
}

// A fatal JVM error (a native allocation that failed, say) ends the app with _exit(1), and a plugin's
// System.exit with exit(): neither leaves a crash log or a MetricKit report, so the app just vanishes
// (issue #159). The JVM calls these hooks first; abort() instead, so the crash is reported with its stack.
// The JVM log (embedded-jvm.log) has the fatal error's message.
static void abortHook(void) {
    fprintf(stderr, "The Java runtime hit a fatal error\n");
    abort();
}
static void exitHook(jint code) {
    fprintf(stderr, "Java code called exit(%d)\n", (int)code);
    abort();
}
// Native code linked with the runtime can call exit() too: Unicorn did when it could not reserve its
// translation buffer on a 3 GB iPad (issue #563), and the app vanished without a report. iOS and tvOS apps
// never exit by themselves, so once the runtime runs, an exit() is a failure: abort() to report its stack.
// An iPad app on a Mac does exit when quit, so it is left alone there.
#if TARGET_OS_IOS || TARGET_OS_TV
static void nativeExitHook(void) {
    fprintf(stderr, "Native code called exit()\n");
    abort();
}
#endif

// The JVM installs handlers for the fault signals, but Zero's handler first asks for the signal's pc, which Zero
// can't give (os::Posix::ucontext_get_pc is ShouldNotCallThis), so it aborts with "should not call" before it looks
// at the signal: it never handles one (JVM_handle_bsd_signal+120 in every such report). A fault anywhere in the app
// after the JVM started, in a plugin's native library or in SwiftUI on the main thread, was reported as that abort
// without the faulting frame (815fe35ec381, ce435f5f1cfd). The handlers from before the JVM go back, so a fault ends
// the app as it would without the JVM, and its crash report shows where it happened. The JVM loses nothing: its
// handler never got past that abort for any signal (Zero checks stack depth and null references in code, not by faults).
// The Mac test of this bridge runs on HotSpot, which does stop its threads by faults on a page it protects: without its
// handlers a run now and then ended in a bus error.
#if TARGET_OS_IOS || TARGET_OS_TV
static const int faultSignals[] = {SIGSEGV, SIGBUS, SIGILL, SIGFPE, SIGTRAP};
enum { faultSignalCount = sizeof(faultSignals) / sizeof(faultSignals[0]) };
static void leaveFaultsToTheSystem(const struct sigaction *before) {
    for (int i = 0; i < faultSignalCount; i++) {
        struct sigaction now;
        if (sigaction(faultSignals[i], NULL, &now) != 0) continue;
        bool changed = (now.sa_flags & SA_SIGINFO) != (before[i].sa_flags & SA_SIGINFO)
            || ((now.sa_flags & SA_SIGINFO) ? now.sa_sigaction != before[i].sa_sigaction : now.sa_handler != before[i].sa_handler);
        if (changed && sigaction(faultSignals[i], &before[i], NULL) == 0) {
            fprintf(stderr, "Signal %d is left to the system, not the Java runtime\n", faultSignals[i]);
        }
    }
}
#endif

// On a memory warning, idle plugin runtimes and sources are closed and the freed heap returned.
static void watchMemoryPressure(const char *resourcePath) {
    static dispatch_source_t source;
    NSString *resources = @(resourcePath);
    dispatch_queue_t queue = dispatch_get_global_queue(QOS_CLASS_UTILITY, 0);
    source = dispatch_source_create(DISPATCH_SOURCE_TYPE_MEMORYPRESSURE, 0, DISPATCH_MEMORYPRESSURE_WARN | DISPATCH_MEMORYPRESSURE_CRITICAL, queue);
    dispatch_source_set_event_handler(source, ^{
        char *result = TVAppleRuntimeRequest(resources.UTF8String, "{\"command\":\"trim\"}");
        free(result);
    });
    dispatch_resume(source);
}

// The app has left the screen: idle plugin runtimes and sources are closed and the freed heap returned, as on a
// memory warning. A suspended app gets no warnings, and iOS ends the largest suspended apps first when it needs
// memory: an app left with a few hundred MB of idle plugin heap was reclaimed in the background (d86271715134).
// A runtime that never started stays unstarted.
void TVAppleRuntimeTrimIfStarted(const char *resourcePath) {
    pthread_mutex_lock(&startLock);
    BOOL running = runtimeVM != NULL && requestMethod != NULL && !failed;
    pthread_mutex_unlock(&startLock);
    if (running) free(TVAppleRuntimeRequest(resourcePath, "{\"command\":\"trim\"}"));
}

// Suspension can invalidate listening sockets while the JVM stays alive. Rebuild the host
// proxies when the app returns; a runtime that never started stays unstarted.
void TVAppleRuntimeRecoverListenersIfStarted(const char *resourcePath) {
    pthread_mutex_lock(&startLock);
    BOOL running = runtimeVM != NULL && requestMethod != NULL && !failed;
    pthread_mutex_unlock(&startLock);
    if (running) free(TVAppleRuntimeRequest(resourcePath, "{\"command\":\"recoverListeners\"}"));
}

char *TVAppleRuntimeRequest(const char *resourcePath, const char *requestJSON) {
    @autoreleasepool {
        if (failed) return failure("The plugin runtime failed. Restart the app to retry.");
        JNIEnv *env = NULL;
        pthread_mutex_lock(&startLock);
        if (!runtimeVM) {
            NSString *root = @(resourcePath);
            NSString *cache = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
            NSString *log = [cache stringByAppendingPathComponent:@"embedded-jvm.log"];
            NSDictionary *attributes = [[NSFileManager defaultManager] attributesOfItemAtPath:log error:NULL];
            // Keep the previous log when starting a new one: it holds the last hang or crash.
            if ([attributes fileSize] > 2 * 1024 * 1024) {
                NSString *previous = [cache stringByAppendingPathComponent:@"embedded-jvm.previous.log"];
                [[NSFileManager defaultManager] removeItemAtPath:previous error:NULL];
                [[NSFileManager defaultManager] moveItemAtPath:log toPath:previous error:NULL];
            }
            freopen(log.UTF8String, "a", stderr);
            setbuf(stderr, NULL);
            fprintf(stderr, "Starting on-device Java runtime\n");
            NSString *host = [root stringByAppendingPathComponent:@"JavaHost"];
            NSString *classpath = [host stringByAppendingPathComponent:@"apple-bindings.jar"];
            classpath = [classpath stringByAppendingFormat:@":%@", [host stringByAppendingPathComponent:@"host.jar"]];
            for (NSString *file in [[[NSFileManager defaultManager] contentsOfDirectoryAtPath:[host stringByAppendingPathComponent:@"lib"] error:NULL] sortedArrayUsingSelector:@selector(compare:)]) {
                if ([file.pathExtension isEqualToString:@"jar"]) classpath = [classpath stringByAppendingFormat:@":%@/lib/%@", host, file];
            }
            unsigned long long wanted = heapLimit(), megabytes = TVAppleRuntimeFittedHeap(wanted, canReserveHeap);
            fprintf(stderr, "Java heap limit %llu MB (wanted %llu MB)\n", megabytes, wanted);
            if (megabytes == 0) {
                fprintf(stderr, "Not enough free address space for the Java heap\n");
                failed=YES; pthread_mutex_unlock(&startLock);
                return failure("Could not start the embedded Java runtime.");
            }
            NSString *heap = [NSString stringWithFormat:@"-Xmx%llum", megabytes];
            // Class metadata outside the 128 MB class space had no limit: it grew with every plugin runtime a long
            // search opened until reserving more address space for it failed, a fatal error that ended the app
            // (#4932: about 1,700 sources, metaspace::VirtualSpaceNode::create_node). Capped, running short is an
            // OutOfMemoryError: the host closes idle runtimes, their classes unload and the request is tried again,
            // or that one source fails. Two open runtimes of large plugins use well under half of it.
            NSString *metaspace = [NSString stringWithFormat:@"-XX:MaxMetaspaceSize=%um", megabytes >= 768 ? 384u : 256u];
            // A fatal error's report (hs_err) goes to Caches, named with this build, where the next launch reports what
            // went wrong (CrashReports.javaError); by default it went to the working folder, which an app can't write.
            NSDictionary *info = NSBundle.mainBundle.infoDictionary;
            NSString *errorFile = [cache stringByAppendingPathComponent:[NSString stringWithFormat:@"embedded-jvm-fatal-%@_%@-%%p.log",
                info[@"CFBundleShortVersionString"] ?: @"0", info[@"CFBundleVersion"] ?: @"0"]];
            // Shrink the committed heap after collections, so memory freed in Java goes back to iOS.
            // Class metadata gets 128 MB of address space instead of the default 1 GB: a 3 GB device may not have
            // 1 GB free in one piece, and then the JVM can't start ("Could not allocate compressed class space")
            // and ends the app. 30 sources of one FTY jar use about 10 MB.
            // The heap shrinks to that ratio at once: by default a full collection gives back 0%, then 10%, then 40% of
            // what is free, so a trim on a memory warning or on leaving the screen that freed 247 MB of the heap
            // returned 27 MB of it to iOS.
            NSArray<NSString *> *arguments = @[heap, @"-Xms32m",
                [@"-XX:ErrorFile=" stringByAppendingString:errorFile], @"-XX:+DisplayVMOutputToStderr", @"-XX:-CreateCoredumpOnCrash", @"-Xss2m", @"-XX:CompressedClassSpaceSize=128m", metaspace, @"-XX:+UseSerialGC", @"-XX:MinHeapFreeRatio=10", @"-XX:MaxHeapFreeRatio=30", @"-XX:-ShrinkHeapInSteps", @"-XX:+DisableAttachMechanism", @"-Xrs",
                @"--add-opens=java.base/java.lang=ALL-UNNAMED", @"--add-opens=java.base/sun.net.www.protocol.jar=ALL-UNNAMED",
                @"--enable-native-access=ALL-UNNAMED",
                @"-Dorg.slf4j.simpleLogger.defaultLogLevel=error",
                // The log names Chinese lines and times; without these it shows "????" and UTC.
                @"-Dstderr.encoding=UTF-8", [@"-Duser.timezone=" stringByAppendingString:NSTimeZone.localTimeZone.name],
                [@"-Djava.home=" stringByAppendingString:[root stringByAppendingPathComponent:@"lib"]],
                [@"-Djava.class.path=" stringByAppendingString:classpath],
                [@"-Djava.io.tmpdir=" stringByAppendingString:NSTemporaryDirectory()]];
            JavaVMOption options[arguments.count + 2];
            for (NSUInteger i=0;i<arguments.count;i++) { options[i].optionString=(char *)arguments[i].UTF8String; options[i].extraInfo=NULL; }
            options[arguments.count]=(JavaVMOption){.optionString="abort",.extraInfo=(void *)abortHook};
            options[arguments.count + 1]=(JavaVMOption){.optionString="exit",.extraInfo=(void *)exitHook};
            JavaVMInitArgs init={.version=JNI_VERSION_1_8,.nOptions=(jint)arguments.count + 2,.options=options,.ignoreUnrecognized=JNI_FALSE};
#if TARGET_OS_IOS || TARGET_OS_TV
            struct sigaction beforeVM[faultSignalCount];
            for (int i = 0; i < faultSignalCount; i++) sigaction(faultSignals[i], NULL, &beforeVM[i]);
#endif
            jint status=JNI_CreateJavaVM(&runtimeVM,(void **)&env,&init);
            if (status != JNI_OK) { runtimeVM=NULL; failed=YES; pthread_mutex_unlock(&startLock); return failure("Could not start the embedded Java runtime."); }
#if TARGET_OS_IOS || TARGET_OS_TV
            leaveFaultsToTheSystem(beforeVM);
#endif
            // The JVM handles SIGPIPE and SIGXFSZ only to ignore them, but its handler first reads the
            // signal's pc, which Zero cannot do, so it aborts the app instead. A write to a closed
            // socket raises SIGPIPE (the player leaving the media proxy mid-stream); ignore both here
            // so such writes fail with an IOException as on other platforms.
            signal(SIGPIPE, SIG_IGN); signal(SIGXFSZ, SIG_IGN);
#if TARGET_OS_IOS || TARGET_OS_TV
            if (!NSProcessInfo.processInfo.isiOSAppOnMac) atexit(nativeExitHook);
#endif
            jclass local=(*env)->FindClass(env,"tvbox/runtime/AppleBootstrap");
            if (local) { bootstrap=(*env)->NewGlobalRef(env,local); (*env)->DeleteLocalRef(env,local); }
            if (bootstrap) requestMethod=(*env)->GetStaticMethodID(env,bootstrap,"request","(Ljava/lang/String;)Ljava/lang/String;");
            if (requestMethod) watchMemoryPressure(resourcePath);
        }
        pthread_mutex_unlock(&startLock);
        if (!env && (*runtimeVM)->AttachCurrentThread(runtimeVM,(void **)&env,NULL) != JNI_OK) {
            return failure("Could not attach the plugin worker.");
        }
        if ((*env)->ExceptionCheck(env) || !requestMethod) {
            (*env)->ExceptionDescribe(env); (*env)->ExceptionClear(env); failed=YES;
            return failure("Could not initialize the plugin libraries. See diagnostic logs.");
        }
        char *result=performRequest(env,requestJSON);
        (*runtimeVM)->DetachCurrentThread(runtimeVM);
        return result;
    }
}
