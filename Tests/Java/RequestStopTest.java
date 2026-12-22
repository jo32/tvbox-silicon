import java.lang.reflect.Method;
import java.util.List;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicLong;
import org.json.JSONObject;
import org.objectweb.asm.ClassWriter;
import org.objectweb.asm.Opcodes;
import tvbox.runtime.HttpDiagnostics;
import tvbox.runtime.InProcessHost;
import tvbox.runtime.PluginSession;

/**
 * Plugins wait for an Android QR sign-in, or a result, in polling loops that never end on this host.
 * A request the app abandons, or one past its deadline, must stop at the next wait, even through
 * the catch (Exception) blocks those loops are wrapped in.
 */
public final class RequestStopTest {
    private static void check(boolean condition, String message) { if (!condition) throw new AssertionError(message); }
    private static String sha256(String text) throws Exception {
        return java.util.HexFormat.of().formatHex(java.security.MessageDigest.getInstance("SHA-256").digest(text.getBytes(java.nio.charset.StandardCharsets.UTF_8)));
    }

    static final class SlowClass {
        static final String ready;
        static { android.os.SystemClock.sleep(600); ready = "ready"; }
    }

    public static void main(String[] args) throws Exception {
        // A long sleep ends soon after the app gives up on the request.
        AtomicLong stop = new AtomicLong();
        HttpDiagnostics.beginRequest(false, stop, null);
        new Thread(() -> { sleep(300); stop.set(System.currentTimeMillis()); }).start();
        long started = System.nanoTime();
        Throwable thrown = null;
        try { android.os.SystemClock.sleep(10_000); } catch (Throwable error) { thrown = error; }
        long waited = (System.nanoTime() - started) / 1_000_000;
        check(thrown instanceof HttpDiagnostics.RequestStopped, "Abandoned sleep did not stop: " + thrown);
        check(waited < 1500, "Abandoned sleep took " + waited + " ms to stop");
        HttpDiagnostics.endRequest();

        // A class that waits in its static initializer keeps working after the request that loaded it stopped.
        HttpDiagnostics.beginRequest(false, new AtomicLong(System.currentTimeMillis() + 50), null);
        try {
            check(SlowClass.ready.equals("ready"), "a stopped request left its class half made");
            thrown = null;
            try { android.os.SystemClock.sleep(20); } catch (Throwable error) { thrown = error; }
            check(thrown instanceof HttpDiagnostics.RequestStopped, "The request went on after the class was ready: " + thrown);
        } finally { HttpDiagnostics.endRequest(); }
        check(SlowClass.ready.equals("ready"), "the class is lost to later requests");

        // Outside a request, sleeping is just sleeping.
        android.os.SystemClock.sleep(20);

        // A spider polling forever behind catch (Exception) ends at its deadline.
        var session = new PluginSession(new PollingSpider());
        started = System.nanoTime();
        thrown = null;
        try { session.request(new JSONObject().put("play", "x").put("flag", "line").put("_deadline", 1)); }
        catch (Throwable error) { thrown = error; }
        waited = (System.nanoTime() - started) / 1_000_000;
        check(thrown instanceof HttpDiagnostics.RequestStopped, "Polling spider was not stopped: " + thrown);
        check(waited >= 900 && waited < 2500, "Deadline of 1 s stopped after " + waited + " ms");
        var envelope = tvbox.runtime.NativeProbe.failure(thrown);
        check("source_timeout".equals(envelope.optString("errorCode")), "Stop was not reported as a timeout: " + envelope);
        stalledInitialization();

        // A plain Exception with a Chinese message is the plugin telling the viewer why (#408), not a crash.
        var told = tvbox.runtime.NativeProbe.failure(new java.lang.reflect.InvocationTargetException(Thrower.plain("还没有配置115 Cookie，请先到配置中心登录")));
        check("plugin_message".equals(told.optString("errorCode")) && "还没有配置115 Cookie，请先到配置中心登录".equals(told.optString("message")), "The plugin's message was not passed on: " + told);
        var crashed = tvbox.runtime.NativeProbe.failure(new java.lang.reflect.InvocationTargetException(Thrower.plain("Index 3 out of bounds")));
        check("plugin_crash".equals(crashed.optString("errorCode")), "A crash was taken for a message: " + crashed);
        var npe = tvbox.runtime.NativeProbe.failure(new java.lang.reflect.InvocationTargetException(Thrower.npe("解析")));
        check("plugin_crash".equals(npe.optString("errorCode")), "Only a plain Exception carries a message: " + npe);

        // A request without a deadline or cancel is never stopped by the host.
        var quick = new PluginSession(new QuickSpider());
        check(quick.request(new JSONObject().put("ids", "1")).contains("vod_id"), "Unstopped request failed");

        // Plugins may change the lists they are given, as TVBox's are (小雅 AListSh sets ids[0], #1298).
        var changing = new PluginSession(new ChangingSpider());
        check(changing.request(new JSONObject().put("ids", "a")).contains("a!"), "A plugin that changes ids failed its detail");
        check(changing.request(new JSONObject().put("flag", "f").put("play", "p").put("detailID", "b")).contains("vip"), "A plugin that changes its lists failed to play");

        // Android QR sign-ins the host cannot show are handed back to the app.
        Method drive = HttpDiagnostics.class.getDeclaredMethod("qrLoginDrive", String.class, String.class);
        drive.setAccessible(true);
        check("quark".equals(drive.invoke(null, "uop.quark.cn", "/cas/ajax/getTokenForQrcodeLogin")), "Quark QR");
        check("uc".equals(drive.invoke(null, "api.open.uc.cn", "/cas/ajax/getServiceTicketByQrcodeToken")), "UC QR");
        check("baidu".equals(drive.invoke(null, "passport.baidu.com", "/v2/api/getqrcode")), "Baidu QR");
        check("baidu".equals(drive.invoke(null, "passport.baidu.com", "/channel/unicast")), "Baidu QR poll");
        check("aliyun".equals(drive.invoke(null, "passport.aliyundrive.com", "/newlogin/qrcode/query.do")), "Aliyun QR poll");
        check("aliyun".equals(drive.invoke(null, "openapi.aliyundrive.com", "/oauth/qrcode/abc")), "Aliyun open QR");
        check(drive.invoke(null, "pan.baidu.com", "/share/list") == null, "A Baidu share listing is not a sign-in");
        check(drive.invoke(null, "api.aliyundrive.com", "/adrive/v3/file/list") == null, "An Aliyun file listing is not a sign-in");
        signInCodes();
        ownDriveSignIn();
        quarkSignIn();
        System.out.println("RequestStopTest passed: abandoned sleeps stop, deadlines stop polling spiders, QR sign-ins hand back, Baidu/Aliyun codes reach the app, Wex lines sign in through the plugin");
    }

    private static void stalledInitialization() throws Exception {
        var root = java.nio.file.Files.createTempDirectory("init-latch");
        var archive = root.resolve("fixture.jar");
        String spider = "com/github/catvod/crawler/Spider";
        String fixture = "com/github/catvod/spider/LatchFixture";
        String latch = "java/util/concurrent/CountDownLatch";
        var writer = new ClassWriter(ClassWriter.COMPUTE_MAXS);
        writer.visit(Opcodes.V19, Opcodes.ACC_PUBLIC, fixture, null, spider, null);
        var constructor = writer.visitMethod(Opcodes.ACC_PUBLIC, "<init>", "()V", null, null);
        constructor.visitCode();
        constructor.visitVarInsn(Opcodes.ALOAD, 0);
        constructor.visitMethodInsn(Opcodes.INVOKESPECIAL, spider, "<init>", "()V", false);
        constructor.visitInsn(Opcodes.RETURN);
        constructor.visitMaxs(0, 0);
        constructor.visitEnd();
        var init = writer.visitMethod(Opcodes.ACC_PUBLIC, "init", "(Landroid/content/Context;Ljava/lang/String;)V", null, null);
        init.visitCode();
        init.visitTypeInsn(Opcodes.NEW, latch);
        init.visitInsn(Opcodes.DUP);
        init.visitLdcInsn("blocked");
        init.visitVarInsn(Opcodes.ALOAD, 0);
        init.visitFieldInsn(Opcodes.GETFIELD, spider, "siteKey", "Ljava/lang/String;");
        init.visitMethodInsn(Opcodes.INVOKEVIRTUAL, "java/lang/String", "equals", "(Ljava/lang/Object;)Z", false);
        init.visitMethodInsn(Opcodes.INVOKESPECIAL, latch, "<init>", "(I)V", false);
        init.visitMethodInsn(Opcodes.INVOKEVIRTUAL, latch, "await", "()V", false);
        init.visitInsn(Opcodes.RETURN);
        init.visitMaxs(0, 0);
        init.visitEnd();
        var search = writer.visitMethod(Opcodes.ACC_PUBLIC, "searchContent", "(Ljava/lang/String;ZLjava/lang/String;)Ljava/lang/String;", null, null);
        search.visitCode();
        search.visitLdcInsn("{\"list\":[{\"vod_id\":\"available\"}]}");
        search.visitInsn(Opcodes.ARETURN);
        search.visitMaxs(0, 0);
        search.visitEnd();
        writer.visitEnd();
        try (var zip = new java.util.zip.ZipOutputStream(java.nio.file.Files.newOutputStream(archive))) {
            zip.putNextEntry(new java.util.zip.ZipEntry(fixture + ".class"));
            zip.write(writer.toByteArray());
            zip.closeEntry();
        }

        System.setProperty("tvbox.spiderInitTimeoutMillis", "500");
        try {
            var common = new JSONObject().put("runtime", "latch-test").put("runtimeCache", root.resolve("runtime").toString())
                .put("jar", archive.toString()).put("conversionCache", root.resolve("converted").toString())
                .put("api", "csp_LatchFixture").put("params", new JSONObject().put("wd", "fixture"));
            var blocked = new JSONObject(common.toString()).put("key", "blocked").put("session", "blocked")
                .put("cache", root.resolve("blocked").toString());
            var healthy = new JSONObject(common.toString()).put("key", "healthy").put("session", "healthy")
                .put("cache", root.resolve("healthy").toString());
            var blockedAnswer = CompletableFuture.supplyAsync(() -> InProcessHost.request(blocked.toString()));
            JSONObject answer = new JSONObject(blockedAnswer.get(4, TimeUnit.SECONDS));
            check("source_timeout".equals(answer.optString("errorCode")), "Stalled init had the wrong outcome: " + answer);
            var healthyAnswer = CompletableFuture.supplyAsync(() -> InProcessHost.request(healthy.toString()));
            JSONObject response = new JSONObject(healthyAnswer.get(4, TimeUnit.SECONDS));
            check(response.optString("result").contains("available"), "The next source in the same archive failed: " + response);
            InProcessHost.closeAll();
        } finally {
            System.clearProperty("tvbox.spiderInitTimeoutMillis");
        }
    }

    /** Baidu and Aliyun sign-ins stay in the plugin: their codes go to the app, and scanning gets time. */
    private static void signInCodes() throws Exception {
        var folder = java.nio.file.Files.createTempDirectory("sign-in");
        Class<?> prompt = Class.forName("tvbox.runtime.LoginPrompt");
        Method capture = prompt.getDeclaredMethod("capture", String.class, okhttp3.Response.class, java.nio.file.Path.class);
        capture.setAccessible(true);
        var baidu = (okhttp3.Response) capture.invoke(null, "baidu", response("https://passport.baidu.com/v2/api/getqrcode?lp=pc",
            "tangram_guid_1({\"imgurl\":\"passport.baidu.com/v2/api/qrcode?sign=abc&lp=pc\",\"sign\":\"abc\"})"), folder);
        check(baidu != null && baidu.body().string().contains("\"sign\":\"abc\""), "The plugin lost its own QR response");
        var code = new JSONObject(java.nio.file.Files.readString(folder.resolve("login-prompt.json")));
        check("baidu".equals(code.getString("drive")) && "https://passport.baidu.com/v2/api/qrcode?sign=abc&lp=pc".equals(code.getString("image")), "Baidu code: " + code);
        var aliyun = (okhttp3.Response) capture.invoke(null, "aliyun", response("https://passport.aliyundrive.com/newlogin/qrcode/generate.do",
            "{\"content\":{\"data\":{\"t\":1,\"ck\":\"x\",\"codeContent\":\"https://passport.aliyundrive.com/qrcodeCheck.htm?lgToken=t\"}}}"), folder);
        check(aliyun != null, "Aliyun response dropped");
        code = new JSONObject(java.nio.file.Files.readString(folder.resolve("login-prompt.json")));
        check("aliyun".equals(code.getString("drive")) && code.getString("content").contains("lgToken=t"), "Aliyun code: " + code);
        // A response without a code hands the sign-in back to the app instead of waiting on nothing.
        check(capture.invoke(null, "baidu", response("https://passport.baidu.com/v2/api/getqrcode", "oops"), folder) == null, "Codeless response was kept");

        Method extend = HttpDiagnostics.class.getDeclaredMethod("extendForSignIn");
        extend.setAccessible(true);
        long now = System.currentTimeMillis();
        AtomicLong running = new AtomicLong(now + 5_000);
        HttpDiagnostics.beginRequest(true, running, folder.toString());
        extend.invoke(null);
        check(running.get() >= now + 170_000, "Scanning got no time: " + (running.get() - now));
        AtomicLong cancelled = new AtomicLong(now - 1);
        HttpDiagnostics.beginRequest(true, cancelled, folder.toString());
        extend.invoke(null);
        check(cancelled.get() == now - 1, "A cancelled request came back to life");
        HttpDiagnostics.endRequest();

        // The sign-in completes: Baidu sets BDUSS, Aliyun reports CONFIRMED.
        Method confirming = prompt.getDeclaredMethod("confirmingDrive", String.class, String.class); confirming.setAccessible(true);
        check("baidu".equals(confirming.invoke(null, "passport.baidu.com", "/v3/login/main/qrbdusslogin")), "Baidu confirmation");
        check("aliyun".equals(confirming.invoke(null, "passport.aliyundrive.com", "/newlogin/qrcode/query.do")), "Aliyun confirmation");
        Method confirms = prompt.getDeclaredMethod("confirms", String.class, String.class, okhttp3.Response.class); confirms.setAccessible(true);
        var cookie = response("https://passport.baidu.com/v3/login/main/qrbdusslogin", "bd__cbs__1({})").newBuilder()
            .addHeader("Set-Cookie", "BDUSS=abc; domain=.baidu.com").build();
        check((Boolean) confirms.invoke(null, "baidu", "/v3/login/main/qrbdusslogin", cookie), "BDUSS cookie not seen as a sign-in");
        check(!(Boolean) confirms.invoke(null, "baidu", "/v3/login/main/qrbdusslogin", response("https://passport.baidu.com/v3/login/main/qrbdusslogin", "x")), "No cookie, no sign-in");
        var confirmed = response("https://passport.aliyundrive.com/newlogin/qrcode/query.do", "{\"content\":{\"data\":{\"qrCodeStatus\":\"CONFIRMED\"}}}");
        check((Boolean) confirms.invoke(null, "aliyun", "/newlogin/qrcode/query.do", confirmed), "Aliyun CONFIRMED not seen");
        check(confirmed.body().string().contains("CONFIRMED"), "Checking consumed the plugin's response");
        check(!(Boolean) confirms.invoke(null, "aliyun", "/newlogin/qrcode/query.do",
            response("https://passport.aliyundrive.com/newlogin/qrcode/query.do", "{\"content\":{\"data\":{\"qrCodeStatus\":\"NEW\"}}}")), "NEW is not a sign-in");

        // The account the confirmation carries goes to the app: Baidu's cookies, Aliyun's refresh token.
        Method account = prompt.getDeclaredMethod("account", String.class, okhttp3.Response.class); account.setAccessible(true);
        var baiduLogin = response("https://passport.baidu.com/v3/login/main/qrbdusslogin", "x").newBuilder()
            .addHeader("Set-Cookie", "BDUSS=bd; domain=.baidu.com").addHeader("Set-Cookie", "STOKEN=st; domain=passport.baidu.com")
            .addHeader("Set-Cookie", "PTOKEN=pt; domain=passport.baidu.com").addHeader("Set-Cookie", "UBI=ignored").build();
        check(java.util.Map.of("baiduCookie", "BDUSS=bd; PTOKEN=pt; STOKEN=st").equals(account.invoke(null, "baidu", baiduLogin)), "Baidu account: " + account.invoke(null, "baidu", baiduLogin));
        String bizExt = java.util.Base64.getEncoder().encodeToString("{\"pds_login_result\":{\"nickName\":\"ä¸­\",\"refreshToken\":\"0123456789abcdef0123456789abcdef\"}}".getBytes(java.nio.charset.StandardCharsets.ISO_8859_1));
        var aliyunLogin = response("https://passport.aliyundrive.com/newlogin/qrcode/query.do", "{\"content\":{\"data\":{\"qrCodeStatus\":\"CONFIRMED\",\"bizExt\":\"" + bizExt + "\"}}}");
        check(java.util.Map.of("token", "0123456789abcdef0123456789abcdef").equals(account.invoke(null, "aliyun", aliyunLogin)), "Aliyun account: " + account.invoke(null, "aliyun", aliyunLogin));

        // After it, the waiting spider ends shortly (the plugin has saved the account) and the app hears it.
        var session = new PluginSession(new SigningInSpider());
        long started = System.nanoTime();
        Throwable thrown = null;
        try { session.request(new JSONObject().put("play", "x").put("flag", "line").put("_folder", folder.toString())); }
        catch (Throwable error) { thrown = error; }
        long waited = (System.nanoTime() - started) / 1_000_000;
        check(thrown instanceof HttpDiagnostics.SignedIn, "The waiting spider did not end after the sign-in: " + thrown);
        check(waited >= 1400 && waited < 3000, "Ended after " + waited + " ms");
        var notice = new JSONObject(java.nio.file.Files.readString(folder.resolve("login-prompt.json")));
        check(notice.optBoolean("signedIn") && "BDUSS=bd".equals(notice.optString("baiduCookie")), "The app was not told: " + notice);

        // Or the viewer signs in on the drive's own page in the app: the waiting spider ends, once.
        var marker = folder.resolve("app-signed-in");
        java.nio.file.Files.writeString(marker, "");
        check(new PluginSession(new QuickSpider()).request(new JSONObject().put("ids", "1").put("_folder", folder.toString())).contains("vod_id"),
            "A request that showed no code was stopped by the app's sign-in");
        java.nio.file.Files.deleteIfExists(marker);
        new Thread(() -> { sleep(300); try { java.nio.file.Files.writeString(marker, ""); } catch (java.io.IOException error) { throw new RuntimeException(error); } }).start();
        started = System.nanoTime();
        thrown = null;
        try { new PluginSession(new PromptedSpider()).request(new JSONObject().put("play", "x").put("flag", "line").put("_folder", folder.toString())); }
        catch (Throwable error) { thrown = error; }
        waited = (System.nanoTime() - started) / 1_000_000;
        check(thrown instanceof HttpDiagnostics.SignedIn, "The app's sign-in did not end the waiting spider: " + thrown);
        check(waited >= 250 && waited < 1500, "Ended " + waited + " ms after the app's sign-in");
        check(!java.nio.file.Files.exists(marker), "The app's sign-in was not used up");
    }

    /**
     * A Wex line whose drive has no sign-in (115 here) gets the plugin's own: its config center's code
     * goes to the app, the host polls until the plugin reports the sign-in, and the line plays.
     */
    private static void ownDriveSignIn() throws Exception {
        Method missing = Class.forName("tvbox.runtime.OwnDriveSignIn").getDeclaredMethod("missingDrive", String.class);
        missing.setAccessible(true);
        check("pan115".equals(missing.invoke(null, "{\"url\":\"\",\"msg\":\"[pan115](resolvePlay) 115 Cookie 未配置或已失效\"}")), "115 sign-in missing");
        check("quark".equals(missing.invoke(null, "{\"msg\":\"[quark](auth) 还没有配置夸克 Cookie，请先去配置中心登录夸克\"}")), "Quark sign-in missing");
        check(missing.invoke(null, "{\"msg\":\"[quark](save) 转存文件失败\"}") == null, "A failed save is not a missing sign-in");
        check(missing.invoke(null, "{\"url\":\"https://cdn.example/v.mp4\",\"msg\":\"[pan115](x) 未配置\"}") == null, "A line that plays needs no sign-in");
        check(missing.invoke(null, "未登录") == null, "Not JSON");

        var folder = java.nio.file.Files.createTempDirectory("own-sign-in");
        var context = new android.content.Context(java.nio.file.Files.createTempDirectory("own-sign-in-profile").toFile(), RequestStopTest.class.getClassLoader());
        var wex = context.getSharedPreferences("NewWexFnw_preferences", 0);
        wex.edit().putString("Wex_auto_danmu", "1").commit();
        try (var bridge = new tvbox.runtime.CloudDriveBridge(folder)) {
            bridge.appAccounts(new JSONObject(), context);
            var spider = new WexSpider();
            var asked = java.util.Collections.synchronizedList(new java.util.ArrayList<String>());
            var shown = new java.util.concurrent.atomic.AtomicReference<String>();
            bridge.setProxy(params -> {
                check("pan".equals(params.get("do")), "Not the config center: " + params);
                String action = params.get("action");
                asked.add(action + ":" + params.get("provider"));
                JSONObject answer = new JSONObject().put("code", 0);
                if (action.equals("loginStart")) answer.put("qrUrl", "https://115.com/scan/dg-fixture").put("taskId", "task-1").put("status", "waiting");
                if (action.equals("loginPoll")) {
                    check("task-1".equals(params.get("taskId")), "Poll lost its task");
                    shown.compareAndSet(null, java.nio.file.Files.readString(folder.resolve("login-prompt.json")));
                    boolean done = asked.stream().filter(entry -> entry.startsWith("loginPoll")).count() >= 2;
                    spider.signedIn = done;
                    // The plugin saves the account in its own preferences.
                    boolean quark = "quark".equals(params.get("provider"));
                    if (done) wex.edit().putString(quark ? "Wex_quark_cookie" : "Wex_pan115_cookie", quark ? "__pus=plugin" : "UID=115").commit();
                    answer.put("status", done ? "success" : "waiting").put("terminal", done);
                }
                return new Object[]{200, "application/json", new java.io.ByteArrayInputStream(answer.toString().getBytes(java.nio.charset.StandardCharsets.UTF_8))};
            });
            spider.drive = "[pan115](resolvePlay) 115 Cookie 未配置或已失效";
            var session = new PluginSession(spider, null, bridge);
            String played = session.request(new JSONObject().put("play", "x").put("flag", "115").put("_deadline", 30).put("_folder", folder.toString()));
            check(new JSONObject(played).optString("url").equals("https://cdn.example/v.mp4"), "The line did not play after the sign-in: " + played);
            check(asked.equals(List.of("loginStart:pan115", "loginPoll:pan115", "loginPoll:pan115")), "Config center calls: " + asked);
            var code = new JSONObject(shown.get());
            check("pan115".equals(code.getString("drive")) && "https://115.com/scan/dg-fixture".equals(code.getString("content")), "Code shown: " + code);
            var notice = new JSONObject(java.nio.file.Files.readString(folder.resolve("login-prompt.json")));
            check(notice.optBoolean("signedIn") && "pan115".equals(notice.optString("drive")), "The app was not told: " + notice);
            var written = notice.getJSONObject("wexPreferences");
            check(written.length() == 1 && "UID=115".equals(written.optString("Wex_pan115_cookie")), "The plugin's 115 sign-in was not offered to the app: " + written);

            // Quark without an app sign-in: the plugin's own code too, never the app's sign-in page.
            asked.clear(); spider.signedIn = false;
            spider.drive = "[quark](auth) 还没有配置夸克 Cookie，请先去配置中心登录夸克";
            String unsigned = session.request(new JSONObject().put("play", "x").put("flag", "quark").put("_deadline", 30).put("_folder", folder.toString()));
            check(new JSONObject(unsigned).optString("url").equals("https://cdn.example/v.mp4") && asked.get(0).equals("loginStart:quark"), "Quark without an app sign-in: " + asked);
            // With an app sign-in the plugin didn't take, the same.
            asked.clear(); spider.signedIn = false;
            wex.edit().remove("Wex_quark_cookie").commit();
            bridge.appAccounts(new JSONObject().put("quarkCookie", "__pus=stale"), context);
            String fallback = session.request(new JSONObject().put("play", "x").put("flag", "quark").put("_deadline", 30).put("_folder", folder.toString()));
            check(new JSONObject(fallback).optString("url").equals("https://cdn.example/v.mp4") && asked.get(0).equals("loginStart:quark"), "Quark fallback: " + asked);
            // The plugin's Quark sign-in goes to the app noted against the app sign-in it replaced.
            var replaced = new JSONObject(java.nio.file.Files.readString(folder.resolve("login-prompt.json"))).getJSONObject("wexPreferences");
            check("__pus=plugin".equals(replaced.optString("Wex_quark_cookie")) && sha256("__pus=stale").equals(replaced.optString("yingxia.replaced.Wex_quark_cookie"))
                && !replaced.has("Wex_pan115_cookie"), "Quark sign-in offered: " + replaced);
        }
    }

    /**
     * FTY's Quark sign-in: its code is shown, not the app's sign-in. Once scanned, the account the plugin
     * fetches next (the drive cookies and Quark's mobile ticket) goes to the app, and the waiting request starts over.
     */
    private static void quarkSignIn() throws Exception {
        Method creates = Class.forName("tvbox.runtime.LoginPrompt").getDeclaredMethod("creates", String.class, String.class); creates.setAccessible(true);
        check((Boolean) creates.invoke(null, "quark", "/cas/ajax/getTokenForQrcodeLogin") && !(Boolean) creates.invoke(null, "uc", "/cas/ajax/getServiceTicketByQrcodeToken"), "Quark/UC code request");
        var folder = java.nio.file.Files.createTempDirectory("quark-sign-in");
        var shown = new java.util.concurrent.atomic.AtomicReference<String>();
        var spider = new QuarkSpider(folder, shown);
        long started = System.nanoTime();
        Throwable thrown = null;
        try { new PluginSession(spider).request(new JSONObject().put("play", "x").put("flag", "夸父原").put("_deadline", 30).put("_folder", folder.toString())); }
        catch (Throwable error) { thrown = error; }
        long waited = (System.nanoTime() - started) / 1_000_000;
        var code = new JSONObject(shown.get());
        check("quark".equals(code.optString("drive")) && code.optString("content").startsWith("https://su.quark.cn/4_eMHBJ?token=qr%2Btoken&client_id=386&"), "Code shown: " + code);
        check(spider.closedAfterScan, "The code stayed up after the scan");
        check(thrown instanceof HttpDiagnostics.SignedIn, "The waiting spider did not start over with the account: " + thrown);
        check(waited < 5000, "Started over after " + waited + " ms");
        var notice = new JSONObject(java.nio.file.Files.readString(folder.resolve("login-prompt.json")));
        check(notice.optBoolean("signedIn") && "__kp=kp; __pus=pus".equals(notice.optString("quarkCookie")) && "mobile-ticket".equals(notice.optString("quarkServiceTicket")),
            "The plugin's Quark account did not reach the app: " + notice);
    }

    /** Runs FTY's Quark QR sign-in against fixtures, then waits like its dialog-bound loop. */
    public static final class QuarkSpider extends com.github.catvod.crawler.Spider {
        final java.nio.file.Path folder;
        final java.util.concurrent.atomic.AtomicReference<String> shown;
        volatile boolean closedAfterScan;
        QuarkSpider(java.nio.file.Path folder, java.util.concurrent.atomic.AtomicReference<String> shown) { this.folder = folder; this.shown = shown; }
        @Override public String playerContent(String flag, String id, List<String> flags) throws Exception {
            var client = new okhttp3.OkHttpClient.Builder().addInterceptor(chain -> {
                String path = chain.request().url().encodedPath();
                String body = switch (path) {
                    case "/cas/ajax/getTokenForQrcodeLogin" -> "{\"status\":2000000,\"data\":{\"members\":{\"token\":\"qr+token\"}}}";
                    case "/cas/ajax/getServiceTicketByQrcodeToken" -> "{\"status\":2000000,\"data\":{\"members\":{\"service_ticket\":\"st-1\"}}}";
                    case "/account/mobileinfo" -> "{\"success\":true,\"data\":{\"serviceTicket\":\"mobile-ticket\"}}";
                    default -> "{}";
                };
                var answer = new okhttp3.Response.Builder().request(chain.request()).protocol(okhttp3.Protocol.HTTP_1_1).code(200).message("OK")
                    .body(okhttp3.ResponseBody.create(body, okhttp3.MediaType.get("application/json")));
                if (path.equals("/account/info")) answer.addHeader("Set-Cookie", "__pus=pus; domain=.quark.cn").addHeader("Set-Cookie", "__kp=kp; domain=.quark.cn");
                return answer.build();
            }).build();
            HttpDiagnostics.execute(client.newCall(new okhttp3.Request.Builder().url("https://uop.quark.cn/cas/ajax/getTokenForQrcodeLogin?client_id=386&v=1.2").build())).close();
            shown.set(java.nio.file.Files.readString(folder.resolve("login-prompt.json")));
            HttpDiagnostics.execute(client.newCall(new okhttp3.Request.Builder().url("https://uop.quark.cn/cas/ajax/getServiceTicketByQrcodeToken?token=qr").build())).close();
            closedAfterScan = new JSONObject(java.nio.file.Files.readString(folder.resolve("login-prompt.json"))).optBoolean("signedIn");
            HttpDiagnostics.execute(client.newCall(new okhttp3.Request.Builder().url("https://pan.quark.cn/account/info?st=st-1").build())).close();
            HttpDiagnostics.execute(client.newCall(new okhttp3.Request.Builder().url("https://pan.quark.cn/account/mobileinfo?st=st-1").build())).close();
            while (true) {
                try { android.os.SystemClock.sleep(200); } catch (Exception ignored) { }
            }
        }
    }

    /** Answers like a Wex drive line: no sign-in for its drive until the plugin has one. */
    public static final class WexSpider extends com.github.catvod.crawler.Spider {
        volatile boolean signedIn;
        volatile String drive;
        @Override public String playerContent(String flag, String id, List<String> flags) throws Exception {
            return signedIn ? new JSONObject().put("parse", 0).put("url", "https://cdn.example/v.mp4").toString()
                : new JSONObject().put("url", "").put("msg", drive).toString();
        }
    }

    /** Shows the app a code (as the host does for Baidu and Aliyun), then waits for the sign-in. */
    public static final class PromptedSpider extends com.github.catvod.crawler.Spider {
        @Override public String playerContent(String flag, String id, List<String> flags) throws Exception {
            Method state = HttpDiagnostics.class.getDeclaredMethod("loginState"); state.setAccessible(true);
            Object current = state.invoke(null);
            var prompted = current.getClass().getDeclaredField("prompted"); prompted.setAccessible(true);
            prompted.setBoolean(current, true);
            while (true) {
                try { android.os.SystemClock.sleep(200); } catch (Exception ignored) { }
            }
        }
    }

    /** Signs in (as the host sees Baidu's BDUSS login), then keeps waiting like FTY's dialog-bound loop. */
    public static final class SigningInSpider extends com.github.catvod.crawler.Spider {
        @Override public String playerContent(String flag, String id, List<String> flags) throws Exception {
            Method signedIn = HttpDiagnostics.class.getDeclaredMethod("signedIn", String.class, java.nio.file.Path.class, okhttp3.Response.class);
            signedIn.setAccessible(true);
            Method folder = HttpDiagnostics.class.getDeclaredMethod("promptFolder"); folder.setAccessible(true);
            signedIn.invoke(null, "baidu", folder.invoke(null), response("https://passport.baidu.com/v3/login/main/qrbdusslogin", "x").newBuilder()
                .addHeader("Set-Cookie", "BDUSS=bd").build());
            while (true) {
                try { android.os.SystemClock.sleep(500); } catch (Exception ignored) { }
            }
        }
    }

    private static okhttp3.Response response(String url, String body) {
        return new okhttp3.Response.Builder().request(new okhttp3.Request.Builder().url(url).build())
            .protocol(okhttp3.Protocol.HTTP_1_1).code(200).message("OK")
            .body(okhttp3.ResponseBody.create(body, okhttp3.MediaType.get("text/javascript"))).build();
    }

    private static void sleep(long millis) { try { Thread.sleep(millis); } catch (InterruptedException ignored) { } }

    /** Waits for a sign-in nobody can give, swallowing every Exception as FTY's drive classes do. */
    public static final class PollingSpider extends com.github.catvod.crawler.Spider {
        @Override public String detailContent(List<String> ids) { return "{\"list\":[{\"vod_id\":\"x\"}]}"; }
        @Override public String playerContent(String flag, String id, List<String> flags) {
            while (true) {
                try { android.os.SystemClock.sleep(500); } catch (Exception ignored) { }
            }
        }
    }

    public static final class ChangingSpider extends com.github.catvod.crawler.Spider {
        @Override public String detailContent(List<String> ids) { ids.set(0, ids.get(0) + "!"); return "{\"list\":[{\"vod_id\":\"" + ids.get(0) + "\"}]}"; }
        @Override public String playerContent(String flag, String id, List<String> vipFlags) { vipFlags.add("vip"); return "{\"url\":\"" + vipFlags.get(0) + "\"}"; }
    }

    public static final class QuickSpider extends com.github.catvod.crawler.Spider {
        @Override public String detailContent(List<String> ids) { return "{\"list\":[{\"vod_id\":\"1\"}]}"; }
    }

    /** Exceptions made in "plugin" code, as their first stack frame shows. */
    static final class Thrower {
        static Exception plain(String message) { return new Exception(message); }
        static NullPointerException npe(String message) { return new NullPointerException(message); }
    }
}
