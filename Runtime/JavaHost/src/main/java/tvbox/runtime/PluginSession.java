package tvbox.runtime;

import com.github.catvod.crawler.Spider;
import org.json.JSONObject;
import java.util.List;

/** Keeps one spider and its detail-dependent playback state alive across requests. */
public final class PluginSession implements HostSession {
    private final Spider spider;
    private final Throwable initializationWarning;
    private String detailID;
    /** The vod_id the plugin's detail answer named, which the app sends back as detailID; 酷狗 answers
     *  with another id than it was asked for and crashes when asked for details with its own. */
    private String detailVideoID;
    private final CloudDriveBridge bridge;

    public PluginSession(Spider spider) { this(spider, null); }
    public PluginSession(Spider spider, Throwable initializationWarning) {
        this(spider, initializationWarning, null);
    }
    public PluginSession(Spider spider, Throwable initializationWarning, CloudDriveBridge bridge) {
        this.spider = spider; this.initializationWarning = initializationWarning; this.bridge = bridge;
    }

    public String recoverProxy(String address) throws Exception {
        return bridge == null ? null : bridge.recoverProxy(address);
    }

    public void recoverListeners() throws Exception {
        if (bridge != null) bridge.recoverListeners();
        CloudDriveBridge.recoverStandardPort();
    }

    public String directMedia(String address) throws Exception {
        return bridge == null ? null : bridge.directMedia(address);
    }

    /**
     * {@code _stopAt} (set by the host) is when the request must end: the app abandoned it, or
     * {@code _deadline} seconds passed once the spider started working on it.
     */
    public String request(JSONObject params) throws Exception {
        // The app opening the source ahead of the viewer (EmbeddedJarHost.warm): by now the runtime is up and the
        // spider exists, its init done, which is all the first real request would have waited for.
        if (params.optBoolean("_warm")) return "{}";
        var stopAt = params.opt("_stopAt") instanceof java.util.concurrent.atomic.AtomicLong value ? value : new java.util.concurrent.atomic.AtomicLong();
        long seconds = params.optLong("_deadline", 0);
        if (seconds > 0) {
            long deadline = System.currentTimeMillis() + seconds * 1000;
            stopAt.accumulateAndGet(deadline, (current, next) -> current == 0 ? next : Math.min(current, next));
        }
        String kind = params.has("proxy") ? "proxy" : params.has("spiderAction") ? "action " + params.optString("spiderAction")
            : params.has("spiderUI") ? "window"
            : params.has("play") ? "play flag=" + params.optString("flag") : params.has("ids") ? "detail"
            : params.has("wd") ? "search" : params.has("t") ? "category" : "home";
        System.err.println("PLUGIN_REQUEST " + java.time.LocalTime.now().withNano(0) + " " + kind + " deadline=" + seconds + "s");
        HttpDiagnostics.beginRequest(params.has("play"), stopAt, params.optString("_folder", null));
        PreparationProgress.loading();
        try { return performRequest(params); }
        finally { PreparationProgress.loading(); HttpDiagnostics.endRequest(); } // Flush the final throttled counters, also on failure.
    }

    private String performRequest(JSONObject params) throws Exception {
        if (params.has("proxy")) return proxy(params.getString("proxy"));
        if (params.has("spiderAction")) return action(params.getString("spiderAction"));
        // The app sends string parameters, so the event arrives as JSON text.
        if (params.has("spiderUI")) return window(params.get("spiderUI") instanceof JSONObject event ? event : new JSONObject(params.getString("spiderUI")));
        if (params.has("play")) {
            String required = params.optString("detailID", "");
            if (!required.isEmpty() && !required.equals(detailID) && !required.equals(detailVideoID)) {
                String detail = content(() -> spider.detailContent(ids(required)), false);
                if (detail == null || detail.isBlank()) throw new IllegalStateException("The source returned no video details before playback");
                detailID = required;
                detailVideoID = videoID(detail);
            }
            Operation play = () -> spider.playerContent(params.optString("flag"), params.getString("play"), new java.util.ArrayList<>());
            String result = content(play, false);
            // The plugin has no sign-in for this line's drive: it signs in itself (the app shows its code), then the line is asked again.
            String drive = bridge == null ? null : OwnDriveSignIn.missingDrive(result);
            if (drive != null && OwnDriveSignIn.signIn(bridge, drive, HttpDiagnostics.promptFolder())) result = content(play, false);
            return bridge == null ? result : bridge.playback(result);
        }
        if (params.has("ids")) {
            String id = params.getString("ids");
            String result = content(() -> spider.detailContent(ids(id)), false);
            detailID = id;
            detailVideoID = videoID(result);
            return result;
        }
        if (params.has("wd")) return content(() -> spider.searchContent(params.getString("wd"), false, params.optString("pg", "1")), true);
        if (params.has("t")) return content(() -> spider.categoryContent(params.getString("t"), params.optString("pg", "1"), true, extend(params)), true);
        JSONObject home = new JSONObject(content(() -> spider.homeContent(true), true, false));
        // Recommendations are optional, and TVBox ignores anything that isn't an object: the aowu
        // Bili spiders answer "[]" here, which used to fail their whole home page.
        String recommended = content(() -> spider.homeVideoContent(), true, false);
        JSONObject recommendations = recommended != null && recommended.trim().startsWith("{") ? new JSONObject(recommended) : new JSONObject();
        var videos = recommendations.optJSONArray("list");
        if (videos != null && videos.length() > 0) home.put("list", videos);
        checkInitialization(home);
        return home.toString();
    }

    /**
     * Runs one of the plugin's settings (a list item with "action", as TVBox calls Spider.action). Most
     * open the plugin's own window on the Activity; its state comes back as "ui" (PluginWindows) with the
     * plugin's toasts as "notices", and the viewer's input goes back as spiderUI requests. When the setting
     * shows nothing because the plugin's thread failed, "error" says why.
     */
    private String action(String name) throws Exception {
        PluginErrors.install();
        long started = System.currentTimeMillis();
        PluginWindows.closeAll();
        PluginWindows.settingOpen(true);
        PluginNotices.take(); // toasts from browsing are not this setting's
        PluginWindows.activity();
        String result = content(() -> spider.action(name), true, false);
        // The window often follows from the plugin's own thread (reading its settings, a request).
        PluginWindows.await(2_500);
        JSONObject answer;
        try { answer = new JSONObject(result); } catch (org.json.JSONException notAnObject) { answer = new JSONObject().put("msg", result); }
        org.json.JSONArray notices = new org.json.JSONArray(PluginNotices.take());
        JSONObject ui = PluginWindows.state();
        boolean silent = answer.optString("msg", "").isBlank() && notices.length() == 0 && ui.getJSONArray("windows").length() == 0 && ui.getJSONArray("links").length() == 0;
        String error = silent ? PluginErrors.since(started) : null;
        if (error != null) answer.put("error", error);
        return answer.put("notices", notices).put("ui", ui).toString();
    }

    /** The viewer's input to the plugin's window ({"kind": "poll"} only reads it again), then its new state. */
    private String window(JSONObject event) throws Exception {
        if ("closeAll".equals(event.optString("kind"))) { PluginWindows.closeAll(); PluginWindows.settingOpen(false); }
        else PluginWindows.handle(event);
        if (!"poll".equals(event.optString("kind"))) {
            // What the tap started on the plugin's threads gets a moment to show (a toast, the next window).
            PluginWindows.settle();
            Thread.sleep(300);
        }
        return new JSONObject().put("notices", new org.json.JSONArray(PluginNotices.take())).put("ui", PluginWindows.state()).toString();
    }

    /**
     * The plugin's answer to a query on Android TVBox's local proxy ({@code do=live&type=txt&ext=…}), which
     * configurations' live playlists point at as {@code http://127.0.0.1:9978/proxy?…}: what FongMi's server
     * would send back for it.
     */
    private String proxy(String query) throws Exception {
        if (bridge == null) throw new IllegalStateException("This plugin has no local proxy");
        return bridge.proxyAnswer(CloudDriveBridge.queryParameters(query)).toString();
    }

    /** A list the plugin may change, as TVBox passes it: 小雅's AListSh rewrites ids.set(0, …) in detailContent, which
     *  failed every detail page on an immutable List.of (#1298). */
    static List<String> ids(String id) { return new java.util.ArrayList<>(List.of(id)); }

    /** The category's filter choices (`filters`, JSON text) as the spider's `extend` map. */
    static java.util.HashMap<String, String> extend(JSONObject params) throws org.json.JSONException {
        var extend = new java.util.HashMap<String, String>();
        String text = params.optString("filters", "");
        if (text.isEmpty()) return extend;
        JSONObject filters = new JSONObject(text);
        for (var keys = filters.keys(); keys.hasNext();) {
            String key = (String) keys.next();
            extend.put(key, filters.optString(key));
        }
        return extend;
    }

    /** Releases this source only; a shared plugin runtime and its native guard stay loaded. */
    public void closeSource() throws Exception {
        try { spider.destroy(); spider.closeHostResources(); }
        finally { if (bridge != null) bridge.close(); }
    }

    public void close() throws Exception {
        try { spider.destroy(); spider.closeHostResources(); }
        finally {
            PluginErrors.uninstall();
            android.os.Looper.shutdown();
            if (bridge != null) bridge.close();
            CloudDriveBridge.closeStandardPort();
            AndroidNativeRuntime.close();
            NativeCalls.close();
            if (spider.getClass().getClassLoader() instanceof java.net.URLClassLoader loader) loader.close();
        }
    }

    private String content(Operation operation, boolean emptyAllowed) throws Exception {
        return content(operation, emptyAllowed, true);
    }
    private String content(Operation operation, boolean emptyAllowed, boolean checkInitialization) throws Exception {
        String result;
        try { result = operation.run(); }
        catch (org.json.JSONException malformed) {
            HttpDiagnostics.throwIfFailed();
            throw malformed;
        }
        // A spider may swallow even a host handoff and return empty/partial content.
        HttpDiagnostics.throwIfLoginRequired();
        if (result != null && !result.isBlank()) {
            if (checkInitialization && initializationWarning != null && emptyAllowed) checkInitialization(new JSONObject(result));
            return result;
        }
        // Empty home/category/search is valid for search-only or utility spiders.
        // Preserve remote failures instead of disguising them as an empty catalog. A spider that
        // caught the host's stop returns nothing: report the stop, not an empty answer.
        HttpDiagnostics.throwIfStopped();
        HttpDiagnostics.throwIfFailed();
        if (checkInitialization && initializationWarning != null) checkInitialization(new JSONObject());
        if (emptyAllowed) return "{}";
        throw new EmptyContentException();
    }

    private void checkInitialization(JSONObject object) {
        if (initializationWarning == null) return;
        var list = object.optJSONArray("list");
        var categories = object.optJSONArray("class");
        if ((list == null || list.length() == 0) && (categories == null || categories.length() == 0)) {
            throw new IllegalStateException("Plugin initialization was incomplete: " + initializationWarning, initializationWarning);
        }
    }

    @FunctionalInterface private interface Operation { String run() throws Exception; }
    public static final class EmptyContentException extends Exception {
        public EmptyContentException() { super("The plugin returned no content"); }
    }

    private static String videoID(String detail) {
        try {
            JSONObject first = new JSONObject(detail).getJSONArray("list").getJSONObject(0);
            return first.has("vod_id") ? first.get("vod_id").toString() : null;
        } catch (Exception notADetail) { return null; }
    }
}
