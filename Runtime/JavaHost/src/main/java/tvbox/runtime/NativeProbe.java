package tvbox.runtime;

import com.github.unidbg.AndroidEmulator;
import com.github.unidbg.linux.android.AndroidResolver;
import com.github.unidbg.linux.android.dvm.*;
import com.github.unidbg.virtualmodule.android.AndroidModule;
import java.io.File;

/** Runs the actual Android ELF library in an emulated guest CPU, never Darwin dlopen. */
public class NativeProbe extends AbstractJni {
    public static void main(String[] args) throws Exception {
        java.security.Security.addProvider(new org.bouncycastle.jce.provider.BouncyCastleProvider());
        var output = System.out;
        System.setOut(System.err);
        boolean serving = args.length == 2 && args[0].equals("--serve");
        var input = new org.json.JSONObject(java.nio.file.Files.readString(new File(args[serving ? 1 : 0]).toPath()));
        try {
            HostSession session = initialize(input);
            if (serving) serve(session, input);
            else { output.println(new org.json.JSONObject().put("result", session.request(input.getJSONObject("params")))); output.flush(); }
            Runtime.getRuntime().halt(0);
        } catch (Throwable error) {
            var failure = failure(error);
            if (serving) writeResponse(new File(input.getString("cache"), "ready.json"), failure);
            else { output.println(failure); output.flush(); }
            Runtime.getRuntime().halt(1);
        }
    }

    public static org.json.JSONObject failure(Throwable error) throws Exception {
        error.printStackTrace(System.err);
        // The host version tells a report from a stale runtime apart from a bug in the current one.
        var result = new org.json.JSONObject().put("error", error.toString()).put("host", BytecodeCompatibility.VERSION);
        var chain = new java.util.ArrayList<Throwable>();
        var visited = java.util.Collections.newSetFromMap(new java.util.IdentityHashMap<Throwable, Boolean>());
        for (Throwable link = error; link != null && visited.add(link); link = link.getCause()) chain.add(link);
        Throwable cause = chain.get(chain.size() - 1);
        if (cause != error) result.put("error", error + ": " + cause);
        // Diagnostics keep the reason; the stack is what makes a later fix possible.
        result.put("trace", trace(chain));
        NoClassDefFoundError missing = null;
        for (Throwable link : chain) if (link instanceof NoClassDefFoundError found) { missing = found; break; }
        // The verifier rejects bytecode that dex conversion got wrong; the JVM names the class in the message.
        LinkageError rejected = null;
        for (Throwable link : chain) if (link instanceof VerifyError || link instanceof ClassFormatError) { rejected = (LinkageError) link; break; }
        HttpDiagnostics.CloudLoginRequired login = null;
        for (Throwable link : chain) if (link instanceof HttpDiagnostics.CloudLoginRequired found) { login = found; break; }
        if (login != null) {
            System.err.println("PLUGIN_LOGIN_REQUIRED " + login.drive);
            result.put("errorCode", "cloud_login_required").put("drive", login.drive);
        } else if (chain.stream().anyMatch(link -> link instanceof HttpDiagnostics.RequestStopped)) {
            System.err.println("PLUGIN_STOPPED " + java.time.LocalTime.now().withNano(0));
            result.put("errorCode", "source_timeout");
        } else if (error instanceof HttpDiagnostics.SourceHTTPException remote) {
            result.put("errorCode", "source_http").put("host", remote.host).put("status", remote.status);
        } else if (error instanceof PluginSession.EmptyContentException) {
            result.put("errorCode", "source_empty");
        } else if (error instanceof java.io.IOException && HttpDiagnostics.host() != null) {
            result.put("errorCode", "source_network").put("host", HttpDiagnostics.host());
        } else if (cause instanceof NativeLibraries.UnsupportedLibrary unsupported) {
            result.put("errorCode", "unsupported_native_library").put("library", unsupported.library);
        } else if (missing != null && missing.getMessage() != null) {
            // A missing Android class is a gap in our Android layer; any other missing class means
            // dex conversion produced a bad reference (for example java/util/Object).
            String name = missing.getMessage().replace('/', '.');
            boolean android = name.startsWith("android.") || name.startsWith("androidx.") || name.startsWith("dalvik.");
            result.put("errorCode", android ? "unsupported_android" : "class_conversion").put("missingClass", name);
        } else if (rejected != null) {
            result.put("errorCode", "class_conversion");
            String name = rejectedClass(rejected.getMessage());
            if (name != null) result.put("brokenClass", name);
        } else if (chain.stream().anyMatch(NativeProbe::androidScreen)) {
            result.put("errorCode", "android_screen");
        } else if (chain.stream().anyMatch(link -> (link instanceof LinkageError && !libraryConflict(link))
            || link instanceof UnsupportedOperationException
            || (link instanceof RuntimeException && "Stub!".equals(link.getMessage())))) {
            result.put("errorCode", "unsupported_android");
        } else if (thrownByPlugin(cause) && pluginMessage(cause) != null) {
            result.put("errorCode", "plugin_message").put("message", pluginMessage(cause));
        } else if (thrownByPlugin(cause)) {
            result.put("errorCode", "plugin_crash");
        }
        return result;
    }

    private static final java.util.regex.Pattern REJECTED = java.util.regex.Pattern.compile(
        "Location:\\s+([\\w/$]+)\\.|(?:in class(?: file)?|class:) ([\\w/$.]*[\\w$])");

    /** The class a VerifyError or ClassFormatError is about, from "Location: com/x/Y.m(...)" or "... in class com/x/Y". */
    public static String rejectedClass(String message) {
        if (message == null) return null;
        var match = REJECTED.matcher(message);
        if (!match.find()) return null;
        return (match.group(1) != null ? match.group(1) : match.group(2)).replace('/', '.');
    }

    /**
     * A NoSuchMethodError on a class outside Android's own packages is a library version conflict in
     * the host's class path, not a plugin reaching for an unsupported Android feature: two org.json
     * jars made the standard {@code JSONArray.remove(int)} report as one (#10491). The JVM names the
     * owner in the message, {@code 'java.lang.Object org.json.JSONArray.remove(int)'}; a message in
     * any other shape keeps the old classification.
     */
    private static boolean libraryConflict(Throwable link) {
        if (!(link instanceof NoSuchMethodError) || link.getMessage() == null) return false;
        String message = link.getMessage().trim();
        int space = message.indexOf(' ');
        int paren = message.indexOf('(');
        if (space < 0 || paren <= space) return false;
        String ownerMethod = message.substring(space + 1, paren);
        int dot = ownerMethod.lastIndexOf('.');
        if (dot <= 0) return false;
        String owner = ownerMethod.substring(0, dot);
        // Android ships org.apache.http and com.android.* too, and its java.* has methods the JDK's lacks.
        return java.util.stream.Stream.of("android.", "androidx.", "dalvik.", "com.android.", "java.", "javax.", "libcore.", "org.apache.http.")
            .noneMatch(owner::startsWith);
    }

    /** FTY's native loader returns null however the spider failed; loading the class ourselves recovers why. */
    public static IllegalStateException spiderFailed(String name, ClassLoader loader) {
        var failed = new IllegalStateException("Spider creation failed");
        if (loader != null) {
            try { Class.forName(name, true, loader); }
            catch (Throwable cause) { failed.initCause(cause); }
        }
        return failed;
    }

    /**
     * A "Stub!" from Android's drawing, view or dialog classes: the plugin tried to show its own screen,
     * such as a config center's QR code or a drive's sign-in dialog. The app has its own sign-in instead.
     */
    private static boolean androidScreen(Throwable error) {
        if (!(error instanceof RuntimeException) || !"Stub!".equals(error.getMessage()) || error.getStackTrace().length == 0) return false;
        String owner = error.getStackTrace()[0].getClassName();
        return owner.startsWith("android.graphics.") || owner.startsWith("android.widget.") || owner.startsWith("android.view.")
            || owner.startsWith("android.app.AlertDialog") || owner.equals("android.app.Dialog");
    }

    private static final java.util.regex.Pattern HAN = java.util.regex.Pattern.compile("\\p{IsHan}");

    /**
     * The text of a plain {@code Exception} (or one of the plugin's own exception classes) the plugin threw
     * to tell the viewer something, such as Wex's "还没有配置115 Cookie，请先到配置中心登录" or
     * "123网盘账号密码未配置" for a drive with no sign-in (#408), or null. Only a short Chinese message
     * counts: a crash's exception (a NumberFormatException quoting a title, say) names a class or a value.
     */
    static String pluginMessage(Throwable error) {
        var type = error.getClass();
        if (type != Exception.class && type != RuntimeException.class && !type.getName().startsWith("com.github.catvod.")) return null;
        String text = error.getMessage() == null ? "" : error.getMessage().trim();
        return !text.isEmpty() && text.length() <= 200 && HAN.matcher(text).find() ? text : null;
    }

    /** The first application frame decides: plugin code crashed on its own, not inside our runtime. */
    private static boolean thrownByPlugin(Throwable error) {
        for (var frame : error.getStackTrace()) {
            String owner = frame.getClassName();
            if (owner.startsWith("java.") || owner.startsWith("jdk.") || owner.startsWith("sun.")) continue;
            return !owner.startsWith("tvbox.") && !owner.startsWith("android.") && !owner.startsWith("dalvik.");
        }
        return false;
    }

    /** Each exception in the chain with its first frames, minus reflection plumbing; bounded for the log. */
    static String trace(java.util.List<Throwable> chain) {
        var lines = new java.util.ArrayList<String>();
        for (Throwable link : chain) {
            lines.add((lines.isEmpty() ? "" : "Caused by: ") + link);
            int frames = 0;
            for (var frame : link.getStackTrace()) {
                String owner = frame.getClassName();
                if (owner.startsWith("jdk.internal.reflect.") || owner.startsWith("java.lang.reflect.")) continue;
                if (frames++ == 12) { lines.add("\t..."); break; }
                lines.add("\tat " + frame);
            }
            if (lines.size() >= 40) break;
        }
        return String.join("\n", lines.subList(0, Math.min(lines.size(), 40)));
    }

    private static void serve(HostSession session, org.json.JSONObject input) throws Exception {
        File cache = new File(input.getString("cache"));
        File responses = new File(cache, "responses"); responses.mkdirs();
        writeResponse(new File(cache, "ready.json"), new org.json.JSONObject().put("ready", true));
        var reader = new java.io.BufferedReader(new java.io.InputStreamReader(System.in, java.nio.charset.StandardCharsets.UTF_8));
        String line;
        while ((line = reader.readLine()) != null) {
            var command = new org.json.JSONObject(line);
            String id = command.getString("id");
            if (!id.matches("[A-Za-z0-9-]{1,80}")) throw new IllegalArgumentException("Invalid request identifier");
            org.json.JSONObject response;
            try { response = new org.json.JSONObject().put("result", session.request(command.getJSONObject("params"))); }
            catch (Throwable error) { response = failure(error); }
            writeResponse(new File(responses, id + ".json"), response);
        }
    }

    private static void writeResponse(File file, org.json.JSONObject response) throws Exception {
        var temporary = new File(file.getPath() + ".tmp").toPath();
        java.nio.file.Files.writeString(temporary, response.toString(), java.nio.charset.StandardCharsets.UTF_8);
        java.nio.file.Files.move(temporary, file.toPath(), java.nio.file.StandardCopyOption.REPLACE_EXISTING);
    }

    public static HostSession initialize(org.json.JSONObject input) throws Exception {
        HttpDiagnostics.singleSourceRuntime(true);
        File cache = new File(input.getString("cache")); cache.mkdirs();
        File session = java.nio.file.Files.createTempDirectory(cache.toPath(), "session-").toFile();
        HostEnvironment.cache = cache.getAbsolutePath();
        PreparationProgress.begin(cache.toPath());
        HostEnvironment.converted = input.optString("conversionCache", new File(cache, "converted").getPath());
        if (input.has("subscription")) HostDatabase.subscription = input.getString("subscription");
        var bridge = new CloudDriveBridge(cache.toPath());
        org.json.JSONObject accounts = null;
        if (input.has("cloudAccounts")) {
            var accountPath = java.nio.file.Path.of(input.getString("cloudAccounts"));
            if (java.nio.file.Files.isRegularFile(accountPath)) accounts = new org.json.JSONObject(java.nio.file.Files.readString(accountPath));
        }
        input.put("ext", bridge.extension(input.optString("ext"), accounts));
        File jar = new File(input.getString("jar"));
        HostEnvironment.plugin = jar.getAbsolutePath();
        var guards = NativeLibraries.prepareGuards(jar, session.toPath());
        if (!guards.isEmpty()) System.err.println("ANDROID_GUARDS " + guards.keySet());
        // FTY has a special encrypted class-loader protocol. Other guards (including
        // FishGuard) load through the plugin's own Init and AndroidNativeRuntime JNI.
        var fty = guards.get("ftyguard_v8.so");
        if (fty == null) fty = guards.get("ftyguard-v8.so");
        if (fty == null) return initializeStandard(input, jar, cache, bridge, accounts);
        File library = fty.toFile();
        File root = new File(session, "guest"); root.mkdirs();
        AndroidEmulator emulator = HeadlessAndroidEmulator.start(root);
        {
            emulator.setTimeout(10_000_000L);
            emulator.getMemory().setLibraryResolver(new AndroidResolver(23));
            VM vm = emulator.createDalvikVM();
            vm.setDvmClassFactory(new HierarchyProxyFactory(NativeProbe.class.getClassLoader()).configClassNameMapper(name -> {
                Class<?> handed = dalvik.system.DexClassLoader.guestClass(name);
                if (handed != null) return handed;
                try { return Class.forName(name, false, NativeProbe.class.getClassLoader()); }
                catch (ClassNotFoundException missing) { return dalvik.system.DexClassLoader.pluginClass(name); }
            }));
            vm.setJni(new NativeProbe());
            var jarLoader = new java.net.URLClassLoader(new java.net.URL[]{ jar.toURI().toURL() }, NativeProbe.class.getClassLoader());
            var profile = new File(input.optString("profile", new File(cache, "profile").getPath()));
            PluginLeftovers.unlock(profile);
            var context = new android.app.Application(profile, jarLoader);
            com.github.catvod.spider.Init.application = context;
            vm.setVerbose(Boolean.getBoolean("tvbox.traceJNI"));
            new AndroidModule(emulator, vm).register(emulator.getMemory());
            DalvikModule module = vm.loadLibrary(library, true);
            module.callJNI_OnLoad(emulator);
            System.out.println("JNI_ONLOAD_OK");
            DvmClass nativeClass = vm.resolveClass("com/github/catvod/spider/DexNative");
            NativeCalls.emulator = emulator; NativeCalls.vm = vm; NativeCalls.nativeClass = nativeClass;
            DvmObject<?> value = nativeClass.callStaticJniMethodObject(emulator,
                "native_ting_md5(Ljava/lang/String;)Ljava/lang/String;", new StringObject(vm, "tvbox-runtime-probe"));
            System.out.println("NATIVE_RESULT=" + (value == null ? "null" : value.getValue()));
            var loader = nativeClass.callStaticJniMethodObject(emulator, "getLoader(Ljava/lang/Object;)Ljava/lang/Object;",
                com.github.unidbg.linux.android.dvm.jni.ProxyDvmObject.createObject(vm, context));
            System.out.println("LOADER_RESULT=" + (loader == null ? "null" : loader.getValue()));
            if(loader == null) throw new IllegalStateException("Plugin loader failed");
            String spiderName = "com.github.catvod.spider." + input.getString("api").replace("csp_", "");
            Object spider = com.github.catvod.spider.DexNative.getSpider(loader.getValue(), spiderName);
            if(spider == null) throw spiderFailed(spiderName, loader.getValue() instanceof ClassLoader own ? own : dalvik.system.DexClassLoader.current);
            System.out.println("SPIDER=" + spider.getClass().getName());
            com.github.catvod.crawler.Spider actual = (com.github.catvod.crawler.Spider)spider;
            actual.siteKey = input.optString("key");
            // FTY keeps Baidu/Aliyun sign-ins in its own encrypted files; exchange them with the app's.
            bridge.syncFtyAccounts(accounts, context.getFilesDir().toPath(), cache.toPath());
            actual.init(context, input.optString("ext"));
            bridge.restoreFtyQuarkAccount(accounts, actual.getClass());
            bridge.setDriveProxy(dalvik.system.DexClassLoader.current);
            bridge.setProxy(params -> com.github.catvod.spider.DexNative.proxyInvoke(loader.getValue(), params));
            return new PluginSession(actual, null, bridge);
        }
    }

    /** Ordinary CatVod archives do not require the FTY-specific native loader. */
    private static HostSession initializeStandard(org.json.JSONObject input, File jar, File cache, CloudDriveBridge bridge, org.json.JSONObject accounts) throws Exception {
        var runtime = openStandard(jar, cache, new File(input.optString("profile", new File(cache, "profile").getPath())));
        return createStandardSession(runtime, input, bridge, accounts);
    }

    /**
     * What FongMi's new spider SDK gives every spider before init (JarLoader.newSpider): its network owner,
     * with the web view's cookies, and its local store. Classic spiders don't use them.
     */
    public static void attachSdk(com.github.catvod.crawler.Spider spider) {
        if (spider.siteKey == null || spider.siteKey.isEmpty()) return;
        spider.net = new com.github.catvod.net.Net(new com.github.catvod.net.Net.Cookies() {
            @Override public String getCookie(String url) { return android.webkit.CookieManager.getInstance().getCookie(url); }
            @Override public boolean setCookie(String url, String cookie) { android.webkit.CookieManager.getInstance().setCookie(url, cookie); return true; }
        }, spider.siteKey);
        spider.local = new com.github.catvod.utils.Local(spider.siteKey);
    }

    /** Loader, context and Init state that Android shares between every spider of one archive. */
    public record StandardRuntime(PluginClassLoader loader, android.app.Application context, Throwable initializationWarning) {}

    public static StandardRuntime openStandard(File jar, File cache, File profile) throws Exception {
        var loader = new PluginClassLoader(jar.getAbsolutePath(), cache.getAbsolutePath(), NativeProbe.class.getClassLoader());
        AndroidNativeRuntime.configure(loader, jar, cache);
        PluginLeftovers.unlock(profile);
        var context = new android.app.Application(profile, loader);
        com.github.catvod.spider.Init.application = context;
        // FongMi's new spider SDK reaches the app through com.github.catvod.Runtime.
        com.github.catvod.Runtime.set(context);
        com.github.catvod.Runtime.setToast(PluginNotices::add);
        com.github.catvod.Runtime.setActivity(PluginWindows::activity);
        // FongMi's JSON dialogs (Spider.dialog) have no counterpart in the app yet.
        com.github.catvod.Runtime.setDialog((options, callback) -> com.github.catvod.utils.Task.failedFuture(
            new UnsupportedOperationException("This app can't show the plugin's own dialogs yet. Sign in to the drive in the app's settings instead.")));
        Throwable initializationWarning = null;
        try {
            Class<?> init = loader.loadClass("com.github.catvod.spider.Init");
            init.getMethod("init", android.content.Context.class).invoke(null, context);
        } catch (ClassNotFoundException | NoSuchMethodException absent) {
            // Init is an optional CatVod hook, not a requirement for every plugin.
        } catch (java.lang.reflect.InvocationTargetException failure) {
            // Some plugins start optional Android UI/proxy services here. A source
            // that can return content independently should still be callable.
            initializationWarning = failure.getCause();
            initializationWarning.printStackTrace(System.err);
        }
        return new StandardRuntime(loader, context, initializationWarning);
    }

    public static HostSession createStandardSession(StandardRuntime runtime, org.json.JSONObject input, CloudDriveBridge bridge, org.json.JSONObject accounts) throws Exception {
        var loader = runtime.loader();
        var context = runtime.context();
        String api = input.getString("api");
        if (api.equals("tachiyomi")) {
            // A keiyoushi extension archive: ext is "<packageName>#<sourceId>"
            // ("" for the install probe, whose info lists every source).
            return new TachiyomiSession(new File(HostEnvironment.plugin()), loader, context, input.optString("ext"));
        }
        if (!api.startsWith("csp_")) throw new IllegalArgumentException("Expected a csp_ plugin class");
        CloudDriveBridge.seedDriveCookies(accounts, context.getFilesDir().toPath());
        CloudDriveBridge.seedTVTokens(input.optJSONObject("tvTokens"), context.getFilesDir().toPath());
        CloudDriveBridge.seedWexCookies(accounts, context);
        CloudDriveBridge.seedFongMiPanCookies(accounts, context);
        CloudDriveBridge.useWexJavaThreads(context);
        bridge.appAccounts(accounts, context);
        var spider = (com.github.catvod.crawler.Spider)loader.loadClass("com.github.catvod.spider." + api.substring(4)).getDeclaredConstructor().newInstance();
        spider.siteKey = input.optString("key");
        attachSdk(spider);
        HttpDiagnostics.beginInitialization(OpeningGate.cancelled(input));
        try {
            HttpDiagnostics.checkpoint();
            spider.init(context, bridge.cloudExtension(input.optString("ext"), accounts, spider.getClass()));
            HttpDiagnostics.checkpoint();
        } finally {
            HttpDiagnostics.endRequest();
        }
        bridge.setDriveProxy(loader);
        bridge.setProxy(params -> {
            // FongMi's new SDK: Spider.proxyUrl() addresses the source's own proxy with do=jar.
            if ("jar".equals(params.get("do"))) return spider.proxy(params);
            try { return (Object[])loader.loadClass("com.github.catvod.spider.Proxy").getMethod("proxy", java.util.Map.class).invoke(null, params); }
            catch (ClassNotFoundException | NoSuchMethodException absent) { return spider.proxy(params); }
        });
        return new PluginSession(spider, runtime.initializationWarning(), bridge);
    }
}
